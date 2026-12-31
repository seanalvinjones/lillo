import AVFoundation
import Testing
@testable import LilloCore

struct LivePreviewTests {
    @Test func busyRecognitionDropsIntermediateSnapshotsAndKeepsTheNewest() async {
        let queue = LatestPreviewQueue<Int>()
        for value in 0..<20 { await queue.submit(value) }
        #expect(await queue.take() == 19)
        #expect(await queue.count == 0)
    }

    @Test func longPreviewRetainsOnlyRecentWordsAndContinuesMerging() {
        var preview = LiveTranscript()
        for index in 0..<2000 {
            let text = preview.update("word\(index)", startFrame: Int64(index * 100), endFrame: Int64((index + 1) * 100))
            #expect(text.split(separator: " ").count <= LiveTranscript.wordLimit)
            #expect(text.hasSuffix("word\(index)"))
        }
        #expect(preview.text.split(separator: " ").first == "word1744")
        #expect(preview.update("word1998 word1999 next", startFrame: 199800, endFrame: 200100).hasSuffix("word1999 next"))
    }
    private func buffer(_ values: [Float], channels: UInt32 = 1) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 100, channels: channels)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(values.count))!
        buffer.frameLength = UInt32(values.count)
        for channel in 0..<Int(channels) {
            for (index, value) in values.enumerated() { buffer.floatChannelData![channel][index] = value }
        }
        return buffer
    }
    @Test func silenceAndInvalidConfigurationsDoNotProducePreview() {
        let preview = RollingAudioPreview()
        for seconds in [Double.nan, .infinity, -1, 0] {
            preview.reset(sampleRate: 100, seconds: seconds)
            preview.append(buffer(Array(repeating: 1, count: 50)))
            #expect(preview.snapshot() == nil)
        }
        preview.reset(sampleRate: 100)
        preview.append(buffer(Array(repeating: 0, count: 50)))
        #expect(preview.snapshot() == nil)
    }
    @Test func ringKeepsNewestFramesAndSuppressesLongPause() {
        let preview = RollingAudioPreview()
        preview.reset(sampleRate: 100, seconds: 1)
        preview.append(buffer((1...150).map(Float.init), channels: 2))
        let snapshot = preview.snapshot()
        #expect(snapshot?.startFrame == 50)
        #expect(snapshot?.endFrame == 150)
        #expect(snapshot?.samples == (51...150).map(Float.init))
        preview.append(buffer(Array(repeating: 0, count: 150)))
        #expect(preview.snapshot() == nil)
    }
    @Test func streamingCursorKeepsSilenceAndRejectsLostFrames() {
        let preview = RollingAudioPreview()
        preview.reset(sampleRate: 100, seconds: 1)
        preview.append(buffer([0, 0, 1, 0]))
        #expect(preview.frames(after: 0)?.samples == [0, 0, 1, 0])
        preview.append(buffer(Array(repeating: 2, count: 99)))
        #expect(preview.frames(after: 0) == nil)
        #expect(preview.frames(after: 4)?.samples == Array(repeating: 2, count: 99))
        #expect(preview.frames(after: 104) == nil)
    }
    @Test func transcriptRevisesThenMergesAndRejectsStaleResults() {
        var transcript = LiveTranscript()
        #expect(transcript.update("hello their", startFrame: 0, endFrame: 100) == "hello their")
        #expect(transcript.update("hello there friend", startFrame: 0, endFrame: 200) == "hello there friend")
        #expect(transcript.update("there friend again", startFrame: 100, endFrame: 300) == "hello there friend again")
        #expect(transcript.update("stale", startFrame: 0, endFrame: 100) == "hello there friend again")
        #expect(transcript.update("after a pause", startFrame: 500, endFrame: 600) == "hello there friend again after a pause")
    }
}
