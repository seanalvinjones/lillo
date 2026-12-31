import Foundation
import Testing
@testable import LilloCore

private actor LibraryAnswerGate {
    var continuation: CheckedContinuation<MeetingAnswer, Never>?
    func wait() async -> MeetingAnswer { await withCheckedContinuation { continuation = $0 } }
    func waiting() -> Bool { continuation != nil }
    func release() {
        continuation?.resume(returning: MeetingAnswer(text: "Friday.", quotes: ["Launch is Friday."]))
        continuation = nil
    }
}

struct LibraryQuestionTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_LIBRARY_QUESTION"] == "1"))
    func realLocalModelAnswersOnlySyntheticLibraryEvidence() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await fixture(root, title: "Café schedule", text: "The Café launch is Friday.")
        _ = try await fixture(root, title: "Café budget", text: "The Café launch budget is $42.")
        try await LocalPolisher.warmUp()
        let answer = try await LibraryQuestions(directory: root).answer("When is the Café launch and what is its budget?")
        #expect(answer.answer.contains("Friday") && answer.answer.contains("42"))
        #expect(Set(answer.sources.map(\.meeting_id)).count == 2)
        print("Synthetic library answer: \(answer.answer); verified sources: \(answer.sources.count)")
    }
    @Test func twentyRemovedLibraryQuestionRequestsAreRejected() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await fixture(root, title: "Launch", text: "Launch is Friday.")
        let gate = LibraryAnswerGate()
        let generation = NativeGeneration(directory: root, questions: LocalQuestions(complete: { _, _ in await gate.wait() }))
        func request(_ operation: String, _ payload: [String: String]) async throws -> [String: Any] {
            let raw = try JSONSerialization.data(withJSONObject: ["operation": operation, "payload": payload])
            let response = await generation.handle(raw)
            return try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
        }
        for _ in 0..<20 {
            let rejected = try await request("ask.library", ["question": "When is launch?"])
            #expect(rejected["ok"] as? Bool == false)
            #expect(rejected["result"] == nil)
            #expect(await gate.waiting() == false)
        }
        await generation.stop()
    }
    private func fixture(_ root: URL, title: String, text: String) async throws -> UUID {
        let id = UUID()
        var meeting = NativeMeeting(id: id, directory: root.appendingPathComponent("native-meetings/" + id.uuidString), title: title)
        meeting.segments = [NativeMeetingSegment(source: "microphone", start: 0, end: 1, text: text)]
        try await NativeMeetings(root: root.appendingPathComponent("native-meetings")).save(meeting)
        return id
    }
    @Test func retrievesLateLiteralEvidenceAndDoesNotInferOnNoMatch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let quote = "Café launch is Friday, budget $42."
        let id = try await fixture(root, title: "Planning", text: String(repeating: "Unrelated discussion. ", count: 1000) + quote)
        let file = root.appendingPathComponent("native-meetings/" + id.uuidString + "/meeting.json")
        let original = try Data(contentsOf: file)
        let service = LibraryQuestions(directory: root, questions: LocalQuestions(complete: { _, evidence in
            #expect(evidence.contains(quote))
            return MeetingAnswer(text: "Friday, with a $42 budget.", quotes: [quote])
        }))
        let answer = try await service.answer("When is Café launch?")
        #expect(answer.sources == [LibraryAnswerSource(meeting_id: "native:" + id.uuidString, title: "Planning", quote: quote)])
        #expect(answer.has_more)
        let noInference = LibraryQuestions(directory: root, questions: LocalQuestions(complete: { _, _ in
            Issue.record("No matching evidence must not invoke inference")
            return MeetingAnswer(text: "Unsupported", quotes: [])
        }))
        let absent = try await noInference.answer("What about zebras?")
        #expect(absent.sources.isEmpty && absent.answer.contains("No matching"))
        #expect(try Data(contentsOf: file) == original)
    }
    @Test func rejectsTitleOnlyAndInventedQuotes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await fixture(root, title: "Launch title only evidence", text: "No deadline was agreed.")
        for quote in ["Launch title only evidence", "The deadline is Tuesday."] {
            let service = LibraryQuestions(directory: root, questions: LocalQuestions(complete: { _, _ in
                MeetingAnswer(text: "Unsupported conclusion", quotes: [quote])
            }))
            await #expect(throws: (any Error).self) { try await service.answer("What is the launch deadline?") }
        }
    }
    @Test func boundsSelectedMeetingsAndMakesLimitExplicit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<10 { _ = try await fixture(root, title: "Budget \(i)", text: "Budget remains undecided.") }
        let service = LibraryQuestions(directory: root, questions: LocalQuestions(complete: { _, evidence in
            #expect(evidence.count <= 12000)
            return MeetingAnswer(text: "The selected meetings leave the budget undecided.", quotes: ["Budget remains undecided."])
        }))
        let answer = try await service.answer("What is the budget?")
        #expect(answer.sources.count == 8)
        #expect(answer.has_more && answer.scope.contains("not the entire library"))
    }
}
