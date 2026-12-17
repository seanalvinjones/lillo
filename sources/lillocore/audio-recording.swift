import AVFoundation
import Foundation
import AudioToolbox

public enum RecordingFailure: Error { case alreadyRecording, notRecording, permissionRequired, invalidFormat }

/// Serializes file writes and finalization, including callbacks already in flight.
/// Closing a recording preserves its audio even when downstream recognition fails.
public final class AudioArchive: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var failure: (any Error)?
    public let url: URL

    public init(url: URL, format: AVAudioFormat) throws {
        self.url = url
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecordingFailure.invalidFormat }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        file = try AVAudioFile(forWriting: url, settings: settings,
                              commonFormat: format.commonFormat, interleaved: format.isInterleaved)
    }

    public func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let file, failure == nil else { return }
        do { try file.write(from: buffer) } catch { failure = error }
    }

    public func finish() throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        file?.close()
        file = nil
        if let failure { throw failure }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
        return url
    }
}

/// Permission requests belong to onboarding; start never prompts unexpectedly.
@MainActor
public final class MicrophoneRecorder {
    public nonisolated let preview = RollingAudioPreview()
    private var engine: AVAudioEngine?
    private var archive: AudioArchive?

    public init() {}

    public func start(in directory: URL, inputUID: String = "", onLevel: @escaping @Sendable (Double) -> Void = { _ in }) throws {
        guard engine == nil else { throw RecordingFailure.alreadyRecording }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw RecordingFailure.permissionRequired
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var device = try AudioInputs.usableInput(inputUID, available: AudioInputs.available(),
                                                 defaultID: try? AudioInputs.defaultInputDevice()).deviceID
        let engine = AVAudioEngine()
        let input = engine.inputNode
        guard let unit = input.audioUnit else { throw AudioInputs.Failure.unavailable }
        try AudioInputs.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global, 0, &device, UInt32(MemoryLayout.size(ofValue: device))))
        // Changing AUHAL's device can leave AVAudioInputNode.outputFormat
        // cached from the old default device until its notification is handled.
        // Read the selected device's hardware input and explicitly establish
        // the client format before installing the tap or creating the archive.
        var hardware = AudioStreamBasicDescription()
        var hardwareSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try AudioInputs.check(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input, 1, &hardware, &hardwareSize))
        let format = try Self.captureFormat(hardware)
        try AudioInputs.check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Output, 1, format.streamDescription,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)))
        preview.reset(sampleRate: format.sampleRate)
        let preview = preview
        let archive = try AudioArchive(url: directory.appendingPathComponent("recording-\(UUID()).caf"), format: format)
        input.installTap(onBus: 0, bufferSize: 1024, format: format,
                         block: Self.audioTap(archive: archive, preview: preview, onLevel: onLevel))
        do {
            engine.prepare()
            try engine.start()
            self.archive = archive
            self.engine = engine
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            _ = try? archive.finish()
            throw error
        }
    }

    nonisolated static func captureFormat(_ hardware: AudioStreamBasicDescription) throws -> AVAudioFormat {
        guard hardware.mSampleRate.isFinite, hardware.mSampleRate > 0,
              hardware.mChannelsPerFrame > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: hardware.mSampleRate,
                                        channels: hardware.mChannelsPerFrame) else {
            throw RecordingFailure.invalidFormat
        }
        return format
    }

    // AVFoundation invokes taps on its audio service queue, never MainActor.
    // Explicit isolation avoids a runtime executor assertion at this ObjC boundary.
    nonisolated static func audioTap(archive: AudioArchive, preview: RollingAudioPreview,
                         onLevel: @escaping @Sendable (Double) -> Void) -> AVAudioNodeTapBlock {
        let tap: AVAudioNodeTapBlock = { @Sendable buffer, _ in
            archive.append(buffer)
            preview.append(buffer)
            if let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 {
                var squares: Double = 0
                for i in 0..<Int(buffer.frameLength) { squares += Double(samples[i] * samples[i]) }
                onLevel(min(1, sqrt(squares / Double(buffer.frameLength)) * 8))
            }
        }
        return tap
    }

    public func stop() throws -> URL {
        guard let engine, let archive else { throw RecordingFailure.notRecording }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        self.archive = nil
        return try archive.finish()
    }
}
