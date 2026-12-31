import Foundation
import AVFoundation
import Testing
import SwiftUI
import AppKit
@testable import LilloCore
@testable import LilloNative

private actor SpeakerGate {
    var continuation: CheckedContinuation<[SpeakerTurn], Never>?
    func wait() async -> [SpeakerTurn] { await withCheckedContinuation { continuation = $0 } }
    func waiting() -> Bool { continuation != nil }
    func release() {
        continuation?.resume(returning: [SpeakerTurn(speaker: "late", start: 0, end: 0.5, quality: 1)])
        continuation = nil
    }
}

struct MeetingSpeakerTests {
    @MainActor @Test func nativeSpeakerNamesStayScopedToTrackAndAnalysisAcrossTwentyReopens() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("native-meetings"), id = UUID()
        let meetingDirectory = root.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: meetingDirectory, withIntermediateDirectories: true)
        var record = NativeMeeting(id: id, directory: meetingDirectory, title: "Synthetic")
        record.status = .complete
        record.segments = [.init(source: "microphone", start: 0, end: 1, text: "Keep the original transcript.")]
        try await NativeMeetings(root: root).save(record)
        let originalMeeting = try Data(contentsOf: meetingDirectory.appendingPathComponent("meeting.json"))
        let evidence = MeetingSpeakerEvidence(meetingID: id, created: Date(timeIntervalSince1970: 100), timingIsEstimated: false,
            intervals: [.init(track: "microphone", speaker: "S1", start: 0, end: 1),
                        .init(track: "system", speaker: "S1", start: 0, end: 1)])
        let path = meetingDirectory.appendingPathComponent("speaker-evidence.json")
        let original = try JSONEncoder().encode(evidence)
        try original.write(to: path)
        var current = "microphone:S1"
        for pass in 1...20 {
            let service = MeetingSpeakerAnalysis(root: root, analyze: { _ in [] })
            let name = "Person \(pass)"
            let names = try await service.rename(id: id, speaker: current, name: name)
            #expect(names == ["microphone:S1": name])
            let reopened = MeetingSpeakerAnalysis(root: root, analyze: { _ in [] })
            #expect(try await reopened.names(for: evidence) == names)
            current = name
        }
        let service = MeetingSpeakerAnalysis(root: root, analyze: { _ in [] })
        await #expect(throws: (any Error).self) { try await service.rename(id: id, speaker: "S1", name: "Ambiguous") }
        await #expect(throws: (any Error).self) { try await service.rename(id: id, speaker: "system:S1", name: current) }
        #expect(try Data(contentsOf: path) == original)
        #expect(try Data(contentsOf: meetingDirectory.appendingPathComponent("meeting.json")) == originalMeeting)
        let request = try JSONSerialization.data(withJSONObject: ["operation": "speaker.rename",
            "payload": ["meeting_id": "native:" + id.uuidString, "speaker": current, "name": "Maya"]])
        let response = await NativeWorkspaceCommands(directory: directory).handle(request)
        #expect((try JSONSerialization.jsonObject(with: response) as? [String: Any])?["ok"] as? Bool == true)
        #expect(try await service.names(for: evidence) == ["microphone:S1": "Maya"])
        let model = NativeMeetingModel(directory: directory)
        await model.loadSpeakerEvidence(id: id)
        #expect(model.speakerNames[id] == ["microphone:S1": "Maya"])
        await model.renameSpeaker(id: id, speaker: "Maya", name: "Sam")
        #expect(model.speakerNames[id] == ["microphone:S1": "Sam"])
        let revised = MeetingSpeakerEvidence(meetingID: id, created: Date(timeIntervalSince1970: 101), timingIsEstimated: false, intervals: evidence.intervals)
        try JSONEncoder().encode(revised).write(to: path)
        await model.renameSpeaker(id: id, speaker: "system:S1", name: "Stale assignment")
        #expect(model.speakerError != nil)
        await model.loadSpeakerEvidence(id: id)
        #expect(model.speakerNames[id]?.isEmpty == true)
        #expect(try await service.names(for: revised).isEmpty, "New analysis must not reuse identities assigned to old clusters")
        #expect(try await service.names(for: evidence) == ["microphone:S1": "Sam"], "Previous edits remain preserved")
        await model.shutdown()
        #expect(model.speakerNames.isEmpty)
    }
    @Test func savedSpeakerEvidenceRejectsMalformedIntervalsWithoutChangingSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), directory = root.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("speaker-evidence.json")
        let service = MeetingSpeakerAnalysis(root: root, analyze: { _ in
            Issue.record("Reading saved evidence must not start inference")
            return []
        })
        let valid = MeetingSpeakerInterval(track: "microphone", speaker: "S1", start: 0, end: 1)
        let invalid: [[MeetingSpeakerInterval]] = [
            [.init(track: "microphone", speaker: "S1", start: -1, end: 1)],
            [.init(track: "microphone", speaker: "S1", start: 2, end: 1)],
            [.init(track: "microphone", speaker: "S1", start: 1, end: 1)],
            [.init(track: "unknown", speaker: "S1", start: 0, end: 1)],
            [.init(track: "microphone", speaker: " ", start: 0, end: 1)],
            [valid, valid]
        ]
        for pass in 0..<20 {
            let evidence = MeetingSpeakerEvidence(meetingID: id, created: Date(), timingIsEstimated: false,
                intervals: invalid[pass % invalid.count])
            let bytes = try JSONEncoder().encode(evidence)
            try bytes.write(to: path)
            await #expect(throws: ReduxFailure.self) { try await service.read(id: id) }
            #expect(try Data(contentsOf: path) == bytes)
        }
        let evidence = MeetingSpeakerEvidence(meetingID: id, created: Date(), timingIsEstimated: false,
            intervals: [valid, .init(track: "system", speaker: "S1", start: 0, end: 1)])
        try JSONEncoder().encode(evidence).write(to: path)
        #expect(try await service.read(id: id)?.intervals.count == 2)
    }
    @MainActor @Test func browsingTwentySpeakerTimelinesRetainsOnlyCurrentMeeting() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = NativeMeetingModel(directory: root)
        var latest: UUID?
        for _ in 0..<20 {
            let id = UUID(), directory = root.appendingPathComponent("native-meetings/" + id.uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let evidence = MeetingSpeakerEvidence(meetingID: id, created: Date(), timingIsEstimated: false,
                intervals: [MeetingSpeakerInterval(track: "microphone", speaker: "S1", start: 0, end: 3)])
            try JSONEncoder().encode(evidence).write(to: directory.appendingPathComponent("speaker-evidence.json"))
            await model.loadSpeakerEvidence(id: id)
            #expect(Set(model.speakerEvidence.keys) == [id])
            latest = id
        }
        model.speakerError = "Analysis failed; earlier evidence is retained."
        await model.loadSpeakerEvidence(id: try #require(latest))
        #expect(model.speakerError == "Analysis failed; earlier evidence is retained.")
        await model.loadSpeakerEvidence(id: UUID())
        #expect(model.speakerEvidence.isEmpty)
        await model.shutdown()
        await model.loadSpeakerEvidence(id: try #require(latest))
        #expect(model.speakerEvidence.isEmpty, "A closed model must not resume loading background evidence")
    }
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"] != nil))
    func speakerControlsRenderOffscreenWithoutStartingAnalysis() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        var record = NativeMeeting(id: id, directory: root.appendingPathComponent(id.uuidString), title: "Product planning")
        record.status = .complete
        record.segments = [NativeMeetingSegment(source: "microphone", start: 0, end: 8, text: "The launch review is Friday. Please share your questions before the meeting.")]
        record.segments.append(NativeMeetingSegment(source: "system", start: 9, end: 15, text: "I’ll send the agenda this afternoon."))
        let model = NativeMeetingModel(directory: root)
        model.records = [record]
        model.speakerNames[id] = ["system:S1": "Maya"]
        model.speakerEvidence[id] = MeetingSpeakerEvidence(meetingID: id, created: Date(), timingIsEstimated: false,
            intervals: [MeetingSpeakerInterval(track: "microphone", speaker: "S1", start: 0, end: 8),
                        MeetingSpeakerInterval(track: "system", speaker: "S1", start: 9, end: 15)])
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for dark in [false, true] {
            let view = NSHostingView(rootView: VStack(alignment: .leading, spacing: 12) {
                Text("Speaker names").font(.headline)
                NativeSpeakerNameRow(speakerKey: "microphone:S1", savedName: "Maya") { _ in Issue.record("Rendering must not save") }
                NativeSpeakerNameRow(speakerKey: "system:S1", savedName: nil) { _ in Issue.record("Rendering must not save") }
                NativeMeetingDetail(record: record, meetings: model, transcriptSelected: true)
            }
                .padding(28).frame(width: 720, height: 1000, alignment: .topLeading)
                .background(dark ? Color(white: 0.065) : .white).environment(\.colorScheme, dark ? .dark : .light))
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.frame = NSRect(x: 0, y: 0, width: 720, height: 1000)
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = try #require(bitmap.representation(using: .png, properties: [:]))
            try image.write(to: output.appendingPathComponent("native-speakers-\(dark ? "dark" : "light").png"))
            #expect(view.window == nil && model.speakerAnalysisID == nil)
        }
        await model.shutdown()
    }
    @Test func twentyCancelledAnalysesKeepEarlierEvidenceAndRejectConcurrentWork() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), directory = root.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000))
        buffer.frameLength = 16000
        buffer.floatChannelData![0].initialize(repeating: 0.1, count: 16000)
        let archive = try AudioArchive(url: directory.appendingPathComponent("microphone.caf"), format: format)
        archive.append(buffer); _ = try archive.finish()
        var record = NativeMeeting(id: id, directory: directory, title: "Synthetic")
        record.status = .complete
        try await NativeMeetings(root: root).save(record)
        let previous = MeetingSpeakerEvidence(meetingID: id, created: Date(), timingIsEstimated: true,
            intervals: [MeetingSpeakerInterval(track: "microphone", speaker: "earlier", start: 0, end: 0.5)])
        let path = directory.appendingPathComponent("speaker-evidence.json")
        let bytes = try JSONEncoder().encode(previous)
        try bytes.write(to: path)
        let gate = SpeakerGate()
        let service = MeetingSpeakerAnalysis(root: root, analyze: { _ in await gate.wait() })
        for _ in 0..<20 {
            let work = Task { try await service.identify(id: id) }
            for _ in 0..<500 { if await gate.waiting() { break }; try await Task.sleep(for: .milliseconds(2)) }
            #expect(await gate.waiting())
            await #expect(throws: ReduxFailure.self) { try await service.identify(id: id) }
            work.cancel()
            await gate.release()
            await #expect(throws: CancellationError.self) { try await work.value }
            #expect(try Data(contentsOf: path) == bytes)
        }
        _ = try await NativeMeetings(root: root).progress(id: id, status: .recording, segments: [])
        await #expect(throws: ReduxFailure.self) { try await service.identify(id: id) }
        #expect(!(await gate.waiting()))
    }
    @Test func speakerTimelinePreservesGapsTrackIdentityAndOriginalTranscript() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), directory = root.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sink = MeetingAudioSink(directory: directory)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000))
        buffer.frameLength = 16000
        buffer.floatChannelData![0].initialize(repeating: 0.1, count: 16000)
        sink.appendAudio(buffer, source: "microphone", time: 100)
        sink.appendAudio(buffer, source: "microphone", time: 103)
        sink.appendAudio(buffer, source: "system", time: 100)
        _ = try sink.finish()
        var record = NativeMeeting(id: id, directory: directory, title: "Synthetic meeting")
        record.status = .complete
        record.segments = [NativeMeetingSegment(source: "microphone", start: 0, end: 4, text: "Preserve every original word.")]
        let store = NativeMeetings(root: root)
        try await store.save(record)
        let original = try Data(contentsOf: directory.appendingPathComponent("meeting.json"))
        let audio = try Data(contentsOf: directory.appendingPathComponent("microphone.caf"))
        let service = MeetingSpeakerAnalysis(root: root, analyze: { file in
            [SpeakerTurn(speaker: "S1", start: 0.25, end: file.lastPathComponent == "microphone.caf" ? 1.75 : 0.75, quality: 0.9)]
        })
        let result = try await service.identify(id: id)
        #expect(result.intervals.count == 3)
        let microphone = result.intervals.filter { $0.track == "microphone" }
        #expect(microphone.map(\.start) == [0.25, 3.0])
        #expect(microphone.map(\.end) == [1.0, 3.75])
        #expect(result.intervals.filter { $0.track == "system" }.map(\.start) == [0.25])
        #expect(result.timingIsEstimated == false)
        #expect(try await service.read(id: id)?.intervals.count == 3)
        #expect(try Data(contentsOf: directory.appendingPathComponent("meeting.json")) == original)
        #expect(try Data(contentsOf: directory.appendingPathComponent("microphone.caf")) == audio)
    }
}

struct DisplayLabelTests {
    @Test func displayLabelsRespectTracksAndSavedNames() {
        let turns = [
            NativeMeetingSegment(source: "microphone", start: 0, end: 12, text: "Hello"),
            NativeMeetingSegment(source: "system", start: 1, end: 7, text: "Hi"),
            NativeMeetingSegment(source: "system", start: 8, end: 9, text: "Later")
        ]
        let intervals = [MeetingSpeakerInterval(track: "system", speaker: "S1", start: 1, end: 4),
                         MeetingSpeakerInterval(track: "system", speaker: "S2", start: 4, end: 8)]
        let rows = SpeakerLabels.rows(segments: turns, intervals: intervals, names: ["system:S1": "Maya"], me: " Kim ")
        #expect(rows.map(\.name) == ["Kim", "Maya · Speaker 2", "Other participants"])
        #expect(SpeakerLabels.display("Microphone\nHello\n\nSystem audio\nHi", me: "") == "Me\nHello\n\nOther participants\nHi")
    }
}
