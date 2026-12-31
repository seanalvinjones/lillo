import AVFoundation
import Foundation
import Testing
@testable import LilloCore

private actor FixtureStreamingEngine: StreamingSpeechEngine {
    var count = 0
    var finalized = false
    var cancelled = false
    func begin(_ id: UUID) {}
    func feed(_ samples: [Float], for id: UUID) -> String? { count += samples.count; return "partial" }
    func finish(_ id: UUID) -> String { finalized = true; return "complete tail" }
    func cancel(_ id: UUID) { cancelled = true }
}

struct HandyLiveSessionTests {
    private func append(_ count: Int, to ring: RollingAudioPreview, rate: Double = 48_000) {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(count))!
        buffer.frameLength = UInt32(count)
        for i in 0..<count { buffer.floatChannelData![0][i] = sin(Float(i) * 0.1) * 0.1 }
        ring.append(buffer)
    }
    @Test func finishingIncludesFinalFramesAndConverterTail() async throws {
        let ring = RollingAudioPreview(); ring.reset(sampleRate: 48_000)
        let engine = FixtureStreamingEngine()
        let session = HandyLiveSession(id: UUID(), ring: ring, engine: engine)
        append(24_000, to: ring)
        for _ in 0..<100 where await engine.count == 0 { try await Task.sleep(for: .milliseconds(10)) }
        append(12_000, to: ring)
        let result = await session.finish()
        #expect(result.text == "complete tail")
        #expect(result.inputFrames == 36_000)
        #expect(abs(result.outputFrames - 12_000) <= 1)
        #expect(await engine.count == result.outputFrames)
        #expect(await engine.finalized)
    }
    @Test func overrunCannotProduceAPartialFinalTranscript() async {
        let ring = RollingAudioPreview(); ring.reset(sampleRate: 48_000, seconds: 1)
        append(96_000, to: ring)
        let engine = FixtureStreamingEngine()
        let session = HandyLiveSession(id: UUID(), ring: ring, engine: engine)
        let result = await session.finish()
        #expect(result.text == nil && result.fallbackReason != nil)
        #expect(await engine.cancelled)
        #expect(await !engine.finalized)
    }
    @Test func cancellationNeverReturnsText() async {
        let ring = RollingAudioPreview(); ring.reset(sampleRate: 48_000)
        append(1000, to: ring)
        let engine = FixtureStreamingEngine()
        let session = HandyLiveSession(id: UUID(), ring: ring, engine: engine)
        session.cancel()
        let result = await session.completion.value
        #expect(result.text == nil)
        #expect(await !engine.finalized)
    }
}
