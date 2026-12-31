import Foundation
import Testing
@testable import LilloCore

struct MeetingWorkflowTests {
    @Test func generatedNotesNeverOverwriteEditsMadeWhileGenerationRuns() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), store = NativeMeetings(root: root)
        try await store.save(NativeMeeting(id: id, directory: root.appendingPathComponent(id.uuidString), title: "Notes test"))
        _ = try await store.edit(id: id, notes: "My carefully edited notes")
        #expect(try await store.applyGeneratedNotes(id: id, expected: "", generated: "Generated draft") == false)
        let recovered = try await store.records().first!
        #expect(recovered.notes == "My carefully edited notes")
        let candidates = try FileManager.default.contentsOfDirectory(at: recovered.directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "md" }
        #expect(candidates.count == 1)
        #expect(try String(contentsOf: candidates[0], encoding: .utf8) == "Generated draft")
        #expect(try await store.applyGeneratedNotes(id: id, expected: "My carefully edited notes", generated: "Approved new notes") == true)
        #expect(try await store.records().first?.notes == "Approved new notes")
    }

    @Test func localNotesChunksLongInputAndPreservesEveryWord() async throws {
        actor Inputs {
            var values: [String] = []
            func collect(_ value: String) -> String { values.append(value); return "Notes section" }
        }
        let inputs = Inputs()
        let source = (0..<4000).map { "word\($0)" }.joined(separator: " ")
        let result = try await LocalNotes(generate: { await inputs.collect($0) }).notes(from: source)
        let sent = await inputs.values
        #expect(sent.count > 1)
        #expect(sent.allSatisfy { $0.count <= 12000 })
        #expect(sent.joined(separator: " ") == source)
        #expect(result.contains("## Part 1"))
        #expect(result.contains("Notes section"))
    }

    @Test func chunkPlanCoversAllAudioWithBoundedOverlap() {
        for duration in [0.1, 1, 29, 30, 31, 60, 3600] {
            let chunks = MeetingChunk.plan(duration: duration)
            #expect(chunks.first?.start == 0)
            #expect(abs((chunks.last!.start + chunks.last!.duration) - duration) < 0.0001)
            #expect(chunks.allSatisfy { $0.duration > 0 && $0.duration <= 30 })
            for pair in zip(chunks, chunks.dropFirst()) { #expect(abs(pair.0.start + pair.0.duration - pair.1.start - 1) < 0.0001) }
        }
        #expect(MeetingChunk.plan(duration: .infinity).isEmpty)
        #expect(MeetingChunk.plan(duration: 20, maximum: 10, overlap: 10).isEmpty)
        #expect(MeetingChunk.removeRepeatedPrefix(previous: "Please send the report", next: "the report tomorrow.") == "tomorrow.")
        #expect(MeetingChunk.removeRepeatedPrefix(previous: "I agree", next: "agree completely") == "agree completely")
    }

    @Test func transcriptionProgressPreservesConcurrentTitleAndNotesEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), store = NativeMeetings(root: root)
        let meeting = NativeMeeting(id: id, directory: root.appendingPathComponent(id.uuidString), title: "Original")
        try await store.save(meeting)
        _ = try await store.edit(id: id, title: "Renamed", notes: "Do not overwrite my notes")
        let segment = NativeMeetingSegment(source: "microphone", start: 0, end: 30, text: "Saved first section")
        _ = try await store.progress(id: id, status: .transcribing, segments: [segment])
        let reloaded = try await NativeMeetings(root: root).records().first!
        #expect(reloaded.title == "Renamed")
        #expect(reloaded.notes == "Do not overwrite my notes")
        #expect(reloaded.segments == [segment])
        #expect(reloaded.status == .transcribing)
    }

    @Test func retryMergesSectionsWithoutLosingEarlierText() {
        let first = NativeMeetingSegment(source: "microphone", start: 0, end: 30, text: "First")
        let second = NativeMeetingSegment(source: "system", start: 2, end: 32, text: "Second")
        let third = NativeMeetingSegment(source: "microphone", start: 29, end: 59, text: "Third")
        let combined = NativeMeeting.merging([first, second], [first, third])
        #expect(combined.count == 3)
        #expect(combined.map(\.text) == ["First", "Second", "Third"])
    }
}

extension MeetingWorkflowTests {
    @Test func automaticTitlesRespectManualNamesAndRejectLongSuggestions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), store = NativeMeetings(root: root)
        var meeting = NativeMeeting(id: id, directory: root.appendingPathComponent(id.uuidString), title: "Meeting 10am")
        try await store.save(meeting)
        #expect(try await !store.applyTitle(id: id, expected: meeting.title, suggestion: "Ignore this"))
        meeting.needsTitle = true
        try await store.save(meeting)
        #expect(try await !store.applyTitle(id: id, expected: meeting.title, suggestion: "Here is a very long title for the project"))
        #expect(try await store.applyTitle(id: id, expected: meeting.title, suggestion: "“Spring launch planning”"))
        #expect(try await store.records().first?.title == "Spring launch planning")
        _ = try await store.edit(id: id, title: "My title")
        #expect(try await !store.applyTitle(id: id, expected: meeting.title, suggestion: "Late suggestion"))
        #expect(try await store.records().first?.title == "My title")
    }
}
