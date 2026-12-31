import AVFoundation
import Foundation
import Testing
@testable import LilloCore

struct CapturePolishTests {
    @Test func spokenRepairsKeepCustomInstructionsAndRawInput() {
        let base = "Keep my tone."
        for cue in ["Oh actually never mind, I mean Wednesday", "scratch that", "Sorry, Maya", "Make that eight"] {
            let (instructions, user) = PolishingPrompt.messages(for: cue, instructions: base)
            #expect(instructions.hasPrefix(base))
            #expect(user.hasPrefix(cue + "\nApply"))
            #expect(instructions.contains("final choice"))
            #expect(!instructions.contains(cue))
            var prefs = WritingPreferences()
            prefs.polishingEnabled = false
            #expect(prefs.prepare(cue).text == cue)
        }
        #expect(PolishingPrompt.messages(for: "No changes today.", instructions: base).system == base)
    }

    @Test func captureFormatFollowsSelectedHardwareRatherThanPreviousDevice() throws {
        for (rate, channels) in [(48000.0, UInt32(2)), (24000.0, UInt32(1)), (44100.0, UInt32(2))] {
            var hardware = AudioStreamBasicDescription()
            hardware.mSampleRate = rate; hardware.mChannelsPerFrame = channels
            let format = try MicrophoneRecorder.captureFormat(hardware)
            #expect(format.sampleRate == rate && format.channelCount == channels)
            #expect(format.commonFormat == .pcmFormatFloat32 && !format.isInterleaved)
        }
        #expect(throws: (any Error).self) { try MicrophoneRecorder.captureFormat(AudioStreamBasicDescription()) }
    }

    @Test @MainActor func microphoneTapAcceptsAudioOnBackgroundQueueAcrossTwentyRecordings() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for pass in 0..<20 {
            let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
            let archive = try AudioArchive(url: root.appendingPathComponent("tap-\(pass).caf"), format: format)
            let preview = RollingAudioPreview()
            preview.reset(sampleRate: 16000)
            let tap = TapInvocation(callback: MicrophoneRecorder.audioTap(archive: archive, preview: preview) { level in
                #expect(abs(level - 0.8) < 0.001)
            })
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!, frameCapacity: 8000)!
                    buffer.frameLength = 8000
                    for index in 0..<8000 { buffer.floatChannelData![0][index] = 0.1 }
                    tap.callback(buffer, AVAudioTime(sampleTime: 0, atRate: 16000))
                    continuation.resume()
                }
            }
            #expect(preview.snapshot()?.samples.count == 8000)
            let file = try AVAudioFile(forReading: archive.finish())
            #expect(file.length == 8000)
        }
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_POLISH_SOAK"] == "1"))
    func realLocalPolishingRecoversAcrossTwentyPacedRequests() async throws {
        try await LocalPolisher.warmUp()
        let inputs = ["please send this tomorrow", "Please send the revised plan to Maya before our meeting.",
                      "Please send the revised launch plan to Maya before our meeting tomorrow."]
        var successful = 0, finalSuccessful = 0
        for pass in 0..<20 {
            let input = inputs[pass % inputs.count]
            let budget = DictationSession.polishingBudget(wordCount: input.split(whereSeparator: \.isWhitespace).count)
            let start = ContinuousClock.now
            let result = try await LocalPolisher().polish(input)
            let elapsed = start.duration(to: .now)
            #expect(elapsed < budget + .seconds(1))
            #expect(!result.text.isEmpty)
            #expect(!result.usedFallback || result.text == input)
            if !result.usedFallback { successful += 1; if pass >= 15 { finalSuccessful += 1 } }
            print("Paced local polish \(pass + 1): elapsed=\(elapsed), fallback=\(result.usedFallback)")
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(successful > 0)
        #expect(finalSuccessful > 0)
        print("Paced local polish: \(successful)/20 completed cleanups; final five successes=\(finalSuccessful)")
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_POLISH_SMOKE"] == "1"))
    func realLocalPolishingUsesSyntheticTextAndRespectsFallbackBudgets() async throws {
        if ProcessInfo.processInfo.environment["LILLO_NATIVE_POLISH_PREPARE"] == "1" {
            let start = ContinuousClock.now
            try await LocalPolisher.warmUp()
            print("Local polish model preparation: \(start.duration(to: .now))")
        }
        let samples = ["Please send this tomorrow.", "Please send the revised plan to Maya before our meeting.",
                       "Please send the revised launch plan to Maya before our meeting tomorrow."]
        for pass in 0..<6 {
            let input = samples[pass % samples.count]
            let words = input.split(whereSeparator: \.isWhitespace).count
            let budget = DictationSession.polishingBudget(wordCount: words)
            let start = ContinuousClock.now
            let result = try await LocalPolisher().polish(input)
            let elapsed = start.duration(to: .now)
            #expect(!result.text.isEmpty)
            #expect(!result.usedFallback || result.text == input)
            #expect(elapsed < budget + .seconds(1))
            print("Synthetic local polish pass \(pass + 1): words=\(words), elapsed=\(elapsed), fallback=\(result.usedFallback)")
        }
    }

    @Test func twentyDeadlineAndCancellationRacesRejectUncooperativeLateResults() async throws {
        for _ in 0..<20 {
            let request = HeldPolishRequest()
            let watchdog = Task { try? await Task.sleep(for: .seconds(2)); await request.release() }
            let result = try await LocalPolisher { _ in await request.wait() }.polish("all original words", budget: .milliseconds(5))
            let early = await !request.released
            watchdog.cancel(); await request.release()
            #expect(early && result.usedFallback && result.text == "all original words")

            let cancelled = HeldPolishRequest()
            let work = Task { try await LocalPolisher { _ in await cancelled.wait() }.polish("do not paste", budget: .seconds(5)) }
            let deadline = ContinuousClock.now + .seconds(2)
            while await !cancelled.waiting, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
            let cancellationWatchdog = Task { try? await Task.sleep(for: .seconds(2)); await cancelled.release() }
            work.cancel()
            await #expect(throws: CancellationError.self) { try await work.value }
            let cancelledEarly = await !cancelled.released
            cancellationWatchdog.cancel(); await cancelled.release()
            #expect(cancelledEarly)
        }
    }

    @Test func fallbackDoesNotWaitForAnUncooperativeRequestToFinish() async throws {
        let request = HeldPolishRequest()
        let watchdog = Task { try? await Task.sleep(for: .seconds(1)); await request.release() }
        let result = try await LocalPolisher { _ in await request.wait() }.polish("keep every word", budget: .milliseconds(10))
        let returnedBeforeRequestFinished = await !request.released
        watchdog.cancel()
        await request.release()
        #expect(returnedBeforeRequestFinished)
        #expect(result.usedFallback && result.text == "keep every word")
    }
    @Test func localHTTPPolishingDisablesReasoningAndReturnsDirectAnswer() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PolishRequestProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let result = try await LocalPolisher(session: session, instructions: "Keep names. ${output}", requests: LocalModelRequests()).polish("hello world", budget: .seconds(2))
        #expect(result.text == "Hello, world.")
        #expect(!result.usedFallback)
    }
    @Test func shortAudioIsPaddedWithoutChangingCapturedSamples() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for frames in [1, 1600, 4799, 4800, 4801, 16000] {
            let source = root.appendingPathComponent("source-\(frames).caf")
            let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
            buffer.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames { buffer.floatChannelData![0][i] = 0.125 }
            let archive = try AudioArchive(url: source, format: format)
            archive.append(buffer); _ = try archive.finish()
            let original = try Data(contentsOf: source)
            let target = root.appendingPathComponent("output-\(frames).f32")
            let count = try ReduxAudio.prepare(recording: source, destination: target)
            #expect(count == max(4800, frames))
            let bytes = try Data(contentsOf: target)
            let samples = bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            #expect(samples.prefix(frames).allSatisfy { $0 == 0.125 })
            #expect(samples.dropFirst(frames).allSatisfy { $0 == 0 })
            #expect(try Data(contentsOf: source) == original)
        }
    }

    @Test func emptyAudioIsRejectedBeforeCreatingModelInput() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("empty.caf")
        let archive = try AudioArchive(url: source, format: AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!)
        _ = try archive.finish()
        let target = root.appendingPathComponent("empty.f32")
        #expect(throws: (any Error).self) { try ReduxAudio.prepare(recording: source, destination: target) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func reduxConversionHandlesStereoAndPreservesOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        buffer.frameLength = 48000
        for channel in 0..<2 {
            for frame in 0..<48000 { buffer.floatChannelData![channel][frame] = Float(sin(Double(frame) * 0.04)) * 0.1 }
        }
        let source = root.appendingPathComponent("source.caf")
        let archive = try AudioArchive(url: source, format: format)
        archive.append(buffer)
        _ = try archive.finish()
        let before = try Data(contentsOf: source)
        let target = root.appendingPathComponent("redux.f32")
        let samples = try ReduxAudio.prepare(recording: source, destination: target)
        #expect(abs(samples - 16000) < 64)
        let bytes = try Data(contentsOf: target)
        #expect(bytes.count == samples * 4)
        #expect(bytes.withUnsafeBytes { raw in raw.bindMemory(to: Float.self).contains { abs($0) > 0.01 } })
        #expect(try Data(contentsOf: source) == before)
        #expect(throws: (any Error).self) { try ReduxAudio.prepare(recording: source, destination: target) }
        #expect(try Data(contentsOf: target) == bytes)
        let slice = root.appendingPathComponent("slice.f32")
        let sliceFrames = try ReduxAudio.prepare(recording: source, destination: slice, startTime: 0.25, duration: 0.5)
        #expect(abs(sliceFrames - 8000) < 64)
        #expect(try Data(contentsOf: source) == before)
    }

    @Test func archivePreservesEveryFrameAndClosesBeforeRecognition() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
        buffer.frameLength = 1600
        for i in 0..<1600 { buffer.floatChannelData![0][i] = Float(sin(Double(i) / 12)) * 0.2 }
        for cycle in 0..<20 {
            let path = root.appendingPathComponent("\(cycle).caf")
            let writer = try AudioArchive(url: path, format: format)
            for _ in 0..<10 { writer.append(buffer) }
            #expect(try writer.finish() == path)
            writer.append(buffer) // Late callback cannot append to a finalized recording.
            let reader = try AVAudioFile(forReading: path)
            #expect(reader.length == 16000)
            let actual = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: 16000)!
            var read = 0
            while read < 16000 {
                try reader.read(into: actual)
                guard actual.frameLength > 0 else { break }
                for offset in 0..<Int(actual.frameLength) {
                    #expect(actual.floatChannelData![0][offset] == buffer.floatChannelData![0][(read + offset) % 1600])
                }
                read += Int(actual.frameLength)
            }
            #expect(read == 16000)
            #expect(throws: (any Error).self) { try AudioArchive(url: path, format: format) }
        }
    }

    @Test func polishingDeadlineCancelsSlowWorkAndPreservesAllWords() async throws {
        let polisher = LocalPolisher { _ in try await Task.sleep(for: .seconds(30)); return "late" }
        let clock = ContinuousClock()
        let start = clock.now
        let result = try await polisher.polish("keep every original word here", budget: .milliseconds(20))
        #expect(result.usedFallback)
        #expect(result.text == "keep every original word here")
        #expect(start.duration(to: clock.now) < .seconds(1))
    }

    @Test func successfulCleanupAndEmptyResponse() async throws {
        let good = try await LocalPolisher { _ in "Hello, world." }.polish("hello world")
        #expect(good.text == "Hello, world.")
        #expect(!good.usedFallback)
        let empty = try await LocalPolisher { _ in "  " }.polish("keep this")
        #expect(empty.text == "keep this")
        #expect(empty.usedFallback)
    }

    @Test func callerCancellationDoesNotProducePasteText() async throws {
        let task = Task {
            try await LocalPolisher { _ in try await Task.sleep(for: .seconds(30)); return "late" }.polish("hello")
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

// AVFoundation invokes this legacy block from its own queue. Model that exact
// boundary without microphone access, UI events, or model inference.
private struct TapInvocation: @unchecked Sendable {
    let callback: AVAudioNodeTapBlock
}

private actor HeldPolishRequest {
    private var continuation: CheckedContinuation<String, Never>?
    private(set) var released = false
    var waiting: Bool { continuation != nil }
    func wait() async -> String {
        if released { return "late result" }
        return await withCheckedContinuation { continuation = $0 }
    }
    func release() {
        released = true
        continuation?.resume(returning: "late result")
        continuation = nil
    }
}

private final class PolishRequestProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count <= 0 { break }
                body.append(contentsOf: bytes.prefix(count))
            }
        }
        let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        #expect((payload?["options"] as? [String: Int])?["num_ctx"] == 4096)
        #expect(payload?["think"] as? Bool == false)
        #expect(payload?["stream"] as? Bool == false)
        #expect(payload?["prompt"] as? String == "Keep names. hello world")
        #expect(payload?["system"] as? String == PolishingPrompt.standard.prompt)
        #expect(request.url?.host == "127.0.0.1")
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"response":"Hello, world."}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}


struct TemplatePolishRegressionTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_TEMPLATE_POLISH_SOAK"] == "1"))
    func twentyRealTemplateRequestsPreserveSyntheticSpeech() async throws {
        try await LocalPolisher.warmUp()
        let template = "Polish speech-to-text without changing meaning. Remove hesitations, repeats and false starts. Preserve all facts and names. Return only the cleaned transcript.\n\nTranscript:\n${output}"
        let inputs = ["the blue notebook is on the desk", "please send Maya the notebook tomorrow", "the notebook is blue"]
        var successes = 0
        for index in 0..<20 {
            let input = inputs[index % inputs.count]
            let start = ContinuousClock.now
            let result = try await LocalPolisher(instructions: template).polish(input)
            #expect(result.text.lowercased().contains("notebook"))
            #expect(!result.text.contains("user message"))
            #expect(!result.text.contains("${output}"))
            #expect(!result.usedFallback || result.text == input)
            #expect(start.duration(to: .now) < DictationSession.polishingBudget(wordCount: input.split(separator: " ").count) + .seconds(1))
            if !result.usedFallback { successes += 1 }
            print("Template polish \(index + 1): \(start.duration(to: .now)), fallback=\(result.usedFallback)")
        }
        #expect(successes > 0)
        print("Template polish completed cleanups: \(successes)/20")
    }
}

struct PolishContextTests {
    @Test func contextGrowsWithoutDroppingLongOrUnicodeInput() throws {
        #expect(try LocalPolisher.options(system: "clean", input: "hello")["num_ctx"] == 4096)
        #expect(try LocalPolisher.options(system: "clean", input: String(repeating: "a", count: 5000))["num_ctx"] == 8192)
        #expect(try LocalPolisher.options(system: "clean", input: String(repeating: "語", count: 4000))["num_ctx"] == 16384)
        #expect(throws: (any Error).self) { try LocalPolisher.options(system: "", input: String(repeating: "a", count: 40000)) }
    }

    /// A different num_ctx reloads the model, which outlasts the cleanup budget.
    @Test func correctionsAndLongDictationKeepTheWarmedModelContext() throws {
        let template = String(repeating: "Polish without changing meaning. ", count: 38) + "Return only the cleaned transcript.\n\nTranscript:\n${output}"
        #expect(template.utf8.count > 1250)
        let long = Array(repeating: "please send it Tuesday, actually Wednesday,", count: 25).joined(separator: " ")
        for input in ["", "Send it to Sam, I mean Maya.", long] {
            let (system, user) = PolishingPrompt.messages(for: input, instructions: template)
            #expect(try LocalPolisher.options(system: system, input: user)["num_ctx"] == 4096)
            #expect(system == PolishingPrompt.messages(for: "", instructions: template).system)
        }
    }
}

struct PolishPreparationTests {
    @Test func preparationCachesInstructionsWithoutDictationAndCapsGeneration() async throws {
        let capture = PolishPreparationCapture()
        let requests = LocalModelRequests(transport: { request, _ in
            await capture.append(request)
            return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        try await LocalPolisher.warmUp(instructions: "Keep every name. Transcript: ${output}", requests: requests)
        let bodies = await capture.bodies
        #expect(bodies.count == 2)
        let load = try JSONSerialization.jsonObject(with: bodies[0]) as! [String: Any]
        let prefix = try JSONSerialization.jsonObject(with: bodies[1]) as! [String: Any]
        #expect(load["prompt"] as? String == "")
        #expect(prefix["prompt"] as? String == "Keep every name. Transcript: ")
        #expect(prefix["think"] as? Bool == false)
        #expect((prefix["options"] as? [String: Int])?["num_predict"] == 1)
        #expect((prefix["options"] as? [String: Int])?["num_ctx"] == 4096)
    }
}
private actor PolishPreparationCapture {
    var bodies: [Data] = []
    func append(_ request: URLRequest) { bodies.append(request.httpBody ?? Data()) }
}
