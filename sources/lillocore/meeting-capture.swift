import AVFoundation
import CoreMedia
import ScreenCaptureKit
import Foundation

public struct MeetingAudioSpan: Codable, Sendable {
    public let source: String
    public let hostTime: Double
    public let fileFrame: Int64
    public var frames: Int64
    public let sampleRate: Double
}

public struct MeetingCaptureResult: Codable, Sendable {
    public let directory: URL
    public let tracks: [String: URL]
    public let spans: [MeetingAudioSpan]
    public var timingIsEstimated: Bool? = nil

    /// Recover only known local track names; never trust stale absolute paths
    /// from a moved recording. Missing evidence cannot establish track alignment.
    public static func load(directory: URL) throws -> Self {
        let evidence = directory.appendingPathComponent("audio-evidence.json")
        if let data = try? Data(contentsOf: evidence),
           let saved = try? JSONDecoder().decode(Self.self, from: data),
           !saved.spans.isEmpty,
           saved.spans.allSatisfy({ ["microphone", "system"].contains($0.source) && $0.sampleRate.isFinite && $0.sampleRate > 0 && $0.hostTime.isFinite && $0.fileFrame >= 0 && $0.frames > 0 }) {
            var tracks: [String: URL] = [:]
            for source in Set(saved.spans.map(\.source)) {
                let path = directory.appendingPathComponent(source + ".caf")
                let audio = try AVAudioFile(forReading: path)
                guard saved.spans.filter({ $0.source == source }).allSatisfy({ $0.fileFrame <= audio.length && $0.frames <= audio.length - $0.fileFrame }) else { throw RecordingFailure.invalidFormat }
                tracks[source] = path
            }
            return Self(directory: directory, tracks: tracks, spans: saved.spans, timingIsEstimated: saved.timingIsEstimated)
        }
        var tracks: [String: URL] = [:], spans: [MeetingAudioSpan] = []
        for source in ["microphone", "system"] {
            let path = directory.appendingPathComponent(source + ".caf")
            guard FileManager.default.fileExists(atPath: path.path) else { continue }
            let audio = try AVAudioFile(forReading: path)
            guard audio.length > 0 else { continue }
            tracks[source] = path
            spans.append(MeetingAudioSpan(source: source, hostTime: 0, fileFrame: 0, frames: audio.length, sampleRate: audio.processingFormat.sampleRate))
        }
        guard !tracks.isEmpty else { throw RecordingFailure.invalidFormat }
        return Self(directory: directory, tracks: tracks, spans: spans, timingIsEstimated: true)
    }
}

/// Serial output queue plus a lock serialize finalization and callbacks.
/// Tracks preserve source identity; microphone/system audio are not speaker IDs.
final class MeetingAudioSink: NSObject, SCStreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private let directory: URL
    private var files: [String: AudioArchive] = [:]
    private var frames: [String: Int64] = [:]
    private var spans: [MeetingAudioSpan] = []
    private var lastSpan: [String: Int] = [:]
    private var stopped = false
    private var failure: (any Error)?
    private let failed: (@Sendable (String) -> Void)?
    init(directory: URL, failed: (@Sendable (String) -> Void)? = nil) { self.directory = directory; self.failed = failed }
    var failureMessage: String? { lock.lock(); defer { lock.unlock() }; return failure?.localizedDescription }
    /// Report the first problem at once: a meeting must not look recorded while nothing is saved.
    private func fail(_ error: any Error) {
        lock.lock()
        let first = failure == nil && !stopped
        if failure == nil { failure = error }
        lock.unlock()
        if first { failed?(error.localizedDescription) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sample.isValid, CMSampleBufferDataIsReady(sample), type == .audio || type == .microphone else { return }
        do {
            guard let description = CMSampleBufferGetFormatDescription(sample),
                  let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description),
                  let format = AVAudioFormat(streamDescription: basic) else { throw RecordingFailure.invalidFormat }
            let count = CMSampleBufferGetNumSamples(sample)
            guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
            buffer.frameLength = AVAudioFrameCount(count)
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList)
            guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
            let source = type == .microphone ? "microphone" : "system"
            appendAudio(buffer, source: source, time: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)))
        } catch { fail(error) }
    }

    func appendAudio(_ buffer: AVAudioPCMBuffer, source: String, time: Double) {
        do { try store(buffer, source: source, time: time) } catch { fail(error) }
    }

    private func store(_ buffer: AVAudioPCMBuffer, source: String, time: Double) throws {
        lock.lock(); defer { lock.unlock() }
        guard !stopped, failure == nil else { return }
        let format = buffer.format
        let count = Int(buffer.frameLength)
        if files[source] == nil {
            files[source] = try AudioArchive(url: directory.appendingPathComponent(source + ".caf"), format: format)
        }
        files[source]?.append(buffer)
        let position = frames[source, default: 0]
        if let index = lastSpan[source], abs(spans[index].hostTime + Double(spans[index].frames) / spans[index].sampleRate - time) < 0.025 {
            spans[index].frames += Int64(count)
        } else {
            lastSpan[source] = spans.count
            spans.append(MeetingAudioSpan(source: source, hostTime: time, fileFrame: position, frames: Int64(count), sampleRate: format.sampleRate))
        }
        frames[source] = position + Int64(count)
    }

    func finish() throws -> MeetingCaptureResult {
        lock.lock(); defer { lock.unlock() }
        stopped = true
        var tracks: [String: URL] = [:]
        // Finalize every track even if another track failed.
        for (source, file) in files {
            do { tracks[source] = try file.finish() } catch { if failure == nil { failure = error } }
        }
        let result = MeetingCaptureResult(directory: directory, tracks: tracks, spans: spans)
        try JSONEncoder().encode(result).write(to: directory.appendingPathComponent("audio-evidence.json"), options: .atomic)
        if let failure { throw failure }
        return result
    }
}

@MainActor
public final class MeetingCapture {
    public var onFailure: (@MainActor @Sendable (String) -> Void)?
    private var stream: SCStream?
    private var sink: MeetingAudioSink?
    private var starting = false
    private var stopping = false
    private var generation = UUID()
    private var streamDelegate: MeetingStreamDelegate?
    private var outputQueue: DispatchQueue?
    public init() {}

    /// Called only by an explicit recording action. ScreenCaptureKit may request
    /// system-audio/screen-recording permission; no pixels are written to disk.
    public func start(directory: URL, inputUID: String = "") async throws {
        guard stream == nil, !starting, !stopping else { throw RecordingFailure.alreadyRecording }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw RecordingFailure.permissionRequired }
        starting = true
        defer { starting = false }
        let token = UUID(); generation = token
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard generation == token else { throw CancellationError() }
        guard let display = content.displays.first else { throw RecordingFailure.invalidFormat }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let config = SCStreamConfiguration()
        let selected = try AudioInputs.usableInput(inputUID, available: AudioInputs.available(),
                                                   defaultID: try? AudioInputs.defaultInputDevice())
        config.microphoneCaptureDeviceID = selected.id
        config.width = 2; config.height = 2
        config.minimumFrameInterval = CMTime(seconds: 1, preferredTimescale: 1)
        config.showsCursor = false
        config.capturesAudio = true; config.captureMicrophone = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000; config.channelCount = 2
        let excluded = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
        // The token keeps a late failure of an earlier capture from ending this one.
        let failed: @Sendable (String) -> Void = { [weak self] message in
            Task { @MainActor in
                guard let self, self.generation == token, self.stream != nil else { return }
                _ = try? await self.stop()
                self.onFailure?(message)
            }
        }
        let delegate = MeetingStreamDelegate(failed: failed)
        let stream = SCStream(filter: filter, configuration: config, delegate: delegate)
        let sink = MeetingAudioSink(directory: directory, failed: failed)
        let queue = DispatchQueue(label: "ca.theliminals.lillo.meeting-audio", qos: .userInitiated)
        try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(sink, type: .microphone, sampleHandlerQueue: queue)
        do {
            try await stream.startCapture()
            guard generation == token else {
                try? await stream.stopCapture(); _ = try? sink.finish(); throw CancellationError()
            }
            self.stream = stream; self.sink = sink
            streamDelegate = delegate; outputQueue = queue
            if let message = sink.failureMessage { failed(message) }
        } catch { _ = try? sink.finish(); throw error }
    }

    public func stop() async throws -> MeetingCaptureResult {
        generation = UUID()
        guard let stream, let sink else { throw RecordingFailure.notRecording }
        stopping = true
        defer { stopping = false }
        self.stream = nil; self.sink = nil
        var stopError: (any Error)?
        do { try await stream.stopCapture() } catch { stopError = error }
        let queue = outputQueue
        outputQueue = nil; streamDelegate = nil
        let result: MeetingCaptureResult
        if let queue {
            result = try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    do { continuation.resume(returning: try sink.finish()) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } else { result = try sink.finish() }
        if let stopError { throw stopError }
        return result
    }
}

private final class MeetingStreamDelegate: NSObject, SCStreamDelegate, @unchecked Sendable {
    let failed: @Sendable (String) -> Void
    init(failed: @escaping @Sendable (String) -> Void) { self.failed = failed }
    func stream(_ stream: SCStream, didStopWithError error: any Error) { failed(error.localizedDescription) }
}
