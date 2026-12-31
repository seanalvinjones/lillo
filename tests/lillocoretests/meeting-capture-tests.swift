import Foundation
import AVFoundation
import Testing
@testable import LilloCore

struct MeetingCaptureTests {
    @Test func recoveredAudioCanResumeWithoutMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let id = UUID()
        let recordDirectory = root.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: recordDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
        buffer.frameLength = 1600
        for i in 0..<1600 { buffer.floatChannelData![0][i] = 0.2 }
        let audio = recordDirectory.appendingPathComponent("microphone.caf")
        let archive = try AudioArchive(url: audio, format: format)
        archive.append(buffer); _ = try archive.finish()
        let before = try Data(contentsOf: audio)
        let store = NativeMeetings(root: root)
        let recovered = try await store.records()
        #expect(recovered.count == 1)
        #expect(recovered.first?.status == .interrupted)
        _ = try await store.progress(id: id, status: .transcribing, segments: [])
        let evidence = try MeetingCaptureResult.load(directory: recordDirectory)
        #expect(evidence.timingIsEstimated == true)
        #expect(evidence.spans.first?.frames == 1600)
        #expect(evidence.spans.first?.sampleRate == 16000)
        #expect(evidence.tracks["microphone"] == audio)
        let edited = try await store.edit(id: id, title: "Recovered call")
        #expect(edited.title == "Recovered call")
        #expect(try Data(contentsOf: audio) == before)
    }

    @Test func preservesBothTracksAndTimestampGapsWithoutInventingSpeakers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sink = MeetingAudioSink(directory: root)
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
        buffer.frameLength = 1600
        for i in 0..<1600 { buffer.floatChannelData![0][i] = 0.1 }
        sink.appendAudio(buffer, source: "microphone", time: 100)
        sink.appendAudio(buffer, source: "system", time: 100.05)
        sink.appendAudio(buffer, source: "microphone", time: 100.1)
        sink.appendAudio(buffer, source: "system", time: 101)
        let result = try sink.finish()
        #expect(result.tracks.count == 2)
        #expect(result.spans.count == 3)
        #expect(result.spans.first?.frames == 3200)
        #expect(result.spans.last?.fileFrame == 1600)
        #expect(result.spans.last?.hostTime == 101)
        for track in result.tracks.values { #expect(try AVAudioFile(forReading: track).length == 3200) }
        sink.appendAudio(buffer, source: "microphone", time: 102)
        #expect(try AVAudioFile(forReading: result.tracks["microphone"]!).length == 3200)
        let saved = try JSONDecoder().decode(MeetingCaptureResult.self, from: Data(contentsOf: root.appendingPathComponent("audio-evidence.json")))
        #expect(saved.spans.count == 3)
    }
}
