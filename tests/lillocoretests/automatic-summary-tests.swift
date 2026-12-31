import Foundation
import Testing
import LilloCore
@testable import LilloNative

struct AutomaticSummaryTests {
    @Test func promptNeedsSustainedInputAndRespectsDismissal() {
        #expect(CallAudio.name("us.zoom.xos") == "Zoom")
        #expect(CallAudio.name("com.google.Chrome.helper") == "Chrome")
        #expect(CallAudio.name("ca.theliminals.lillo") == nil)
        #expect(CallAudio.name("com.google.chromeFake") == nil)
        var gate = CallGate()
        #expect(gate.sample(["Zoom"], busy: false) == nil)
        #expect(gate.sample(["Zoom"], busy: false) == "Zoom")
        for _ in 0..<12 { #expect(gate.sample(["Zoom"], busy: false) == nil) }
        for _ in 0..<3 { _ = gate.sample([], busy: false) }
        #expect(gate.sample(["Zoom"], busy: true) == nil)
        #expect(gate.sample(["Zoom"], busy: false) == nil)
    }

    @MainActor @Test func queuedSummariesRespectEditsAndDisabledSetting() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = NativeMeetingModel(directory: root)
        let edits = LibraryEdits(root: root.appendingPathComponent("native-library-edits"))
        let service = LocalNotes(generate: { text in "Draft " + text })
        var meeting = NativeMeeting(id: UUID(), directory: root, title: "Test")
        meeting.segments = [.init(source: "microphone", start: 0, end: 1, text: "Friday")]
        model.scheduleSummary(meeting, service: service, enabled: true)
        #expect(model.generatingNotesID == nil)
        meeting.status = .complete
        model.scheduleSummary(meeting, service: service, enabled: false)
        #expect(model.generatingNotesID == nil)
        let key = "native:" + meeting.id.uuidString
        try await edits.update(meetingID: key, transcript: "Thursday")
        var second = NativeMeeting(id: UUID(), directory: root, title: "Next")
        second.status = .complete; second.segments = meeting.segments
        let otherKey = "native:" + second.id.uuidString
        try await edits.update(meetingID: otherKey, generatedNotes: "Keep me")
        for record in [meeting, meeting, second, second] {
            model.scheduleSummary(record, service: service, enabled: true)
        }
        #expect(model.notesQueue == [second.id])
        for _ in 0..<200 where model.generatingNotesID != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.notesQueue.isEmpty)
        #expect(try await model.generatedDraft(for: meeting.id) == "Draft Thursday")
        #expect(try await model.generatedDraft(for: second.id) == "Keep me")
        let before = try await edits.read(meetingID: "edit")
        try await edits.update(meetingID: "edit", transcript: "Changed")
        #expect(try await !edits.saveAutomaticDraft(meetingID: "edit", expected: before, notes: "Stale"))
    }
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_VERIFY_SUMMARY"] == "1"))
    func localMeetingSummary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = NativeMeetingModel(directory: root)
        var record = NativeMeeting(id: UUID(), directory: root, title: "Synthetic design review")
        record.status = .complete
        record.segments = [.init(source: "microphone", start: 0, end: 2, text: "We decided to launch on Friday. Maya will send the design on Thursday.")]
        model.scheduleSummary(record, enabled: true)
        for _ in 0..<1000 {
            if model.generatingNotesID == nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let draft = try await model.generatedDraft(for: record.id)
        #expect(draft.contains("Maya") && draft.contains("Friday"))
        #expect(model.error == nil)
    }
}
