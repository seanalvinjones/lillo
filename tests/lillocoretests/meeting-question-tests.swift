import Foundation
import Testing
import SwiftUI
import AppKit
@testable import LilloCore
@testable import LilloNative

struct MeetingQuestionTests {
    @MainActor @Test func refreshFindsCLIAnswersWithoutReplacingActiveQuestionWork() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = MeetingQuestionsModel(root: root), store = MeetingAnswers(root: root)
        await model.load("meeting")
        for index in 0..<20 {
            try await store.append(meetingID: "meeting", question: "CLI \(index)", answer: MeetingAnswer(text: "Friday", quotes: ["Launch Friday."]))
            await model.refresh("meeting")
            #expect(model.entries.count == index + 1)
        }
        await model.ask(meetingID: "meeting", question: "When?", transcript: "Launch Friday.", using: LocalQuestions(complete: { _, _ in
            await model.refresh("meeting")
            return MeetingAnswer(text: "Friday", quotes: ["Launch Friday."])
        }))
        #expect(model.entries.count == 21)
        #expect(model.entries.last?.question == "When?")
    }
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"] != nil))
    func questionsRenderOffscreenWithSyntheticSavedAnswer() async throws {
        let output = try #require(ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = MeetingQuestionsModel(root: root)
        await model.ask(meetingID: "snapshot", question: "Who owns the launch?", transcript: "Maya owns the launch.", using: LocalQuestions(complete: { _, _ in
            MeetingAnswer(text: "Maya owns the launch.", quotes: ["Maya owns the launch."])
        }))
        let view = NSHostingView(rootView: MeetingQuestionsView(meetingID: "snapshot", transcript: "Maya owns the launch.", model: model, initiallyExpanded: true)
            .padding(28).frame(width: 680, height: 390, alignment: .topLeading)
            .background(Color.white).environment(\.colorScheme, .light))
        view.appearance = NSAppearance(named: .aqua)
        view.frame = NSRect(x: 0, y: 0, width: 680, height: 390)
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        let directory = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("meeting-questions-light.png"))
        #expect(view.window == nil)
    }

    @Test func missingEvidenceCannotBecomeAnUnsupportedAnswerAndInventedQuotesAreRejected() async throws {
        let missing = LocalQuestions(complete: { _, _ in MeetingAnswer(text: "Invented deadline is Friday", quotes: []) })
        let answer = try await missing.answer("When is it due?", transcript: "The deadline has not been decided.")
        #expect(answer.text == "I couldn't find enough evidence in the selected transcript excerpts to answer this.")
        #expect(answer.quotes.isEmpty)
        let invented = LocalQuestions(complete: { _, _ in MeetingAnswer(text: "Friday", quotes: ["The deadline is Friday."]) })
        await #expect(throws: QuestionError.self) {
            try await invented.answer("When is it due?", transcript: "The deadline has not been decided.")
        }
    }

    @Test func longMeetingRetrievalIsBoundedAndKeepsRelevantLiteralEvidence() {
        let source = String(repeating: "General status discussion. ", count: 1000)
            + "Orion budget is $23,000. Maya owns the launch. "
            + String(repeating: "Unrelated scheduling discussion. ", count: 1000)
        let excerpt = LocalQuestions.excerpts(source, matching: "What is the Orion budget?")
        #expect(excerpt.count <= 12000)
        #expect(excerpt.contains("Orion budget is $23,000."))
    }

    @MainActor @Test func selectingAnotherMeetingCancelsTheOldAnswerWithoutCrossContamination() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = MeetingQuestionsModel(root: root)
        await model.ask(meetingID: "original:one", question: "Who owns it?", transcript: "Maya owns the launch.", using: LocalQuestions(complete: { _, _ in
            await model.load("native:two")
            return MeetingAnswer(text: "Maya", quotes: ["Maya owns the launch."])
        }))
        #expect(!model.busy)
        #expect(model.entries.isEmpty)
        #expect(try await MeetingAnswers(root: root).read(meetingID: "original:one").isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_QUESTION_SMOKE"] == "1"))
    func realLocalQuestionsUseOnlySyntheticEvidence() async throws {
        let source = "Maya owns the Orion launch. The approved budget is $23,000. No launch date has been agreed."
        let clock = ContinuousClock(), start = clock.now
        let answer = try await LocalQuestions().answer("Who owns the Orion launch and what is the approved budget?", transcript: source)
        #expect(answer.text.contains("Maya"))
        #expect(answer.text.contains("23,000"))
        #expect(!answer.quotes.isEmpty)
        let missing = try await LocalQuestions().answer("What is the exact agreed launch date?", transcript: source)
        let missingText = missing.text.lowercased()
        #expect(missing.quotes.isEmpty || (missingText.contains("no ") || missingText.contains("not ")) && missingText.contains("date"))
        print("Synthetic local Q&A completed in \(start.duration(to: clock.now)); known owner/budget and literal citations checked. Missing-date response: \(missing.text)")
    }

    @Test func salesTemplateUsesLocalNonReasoningRequestWithSeparateEvidence() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NotesTemplateProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let result = try await LocalNotes(template: .sales, session: session, requests: LocalModelRequests()).notes(from: "A synthetic customer discussion.")
        #expect(result == "## Customer needs\nA clearer process.")
        #expect(MeetingNoteTemplate.allCases.map(\.rawValue) == ["general", "standup", "one-on-one", "interview", "sales", "follow-up"])
    }
    @MainActor @Test func questionsCancelAndRetryWithoutSavingCancelledOutputForTwentyCycles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = MeetingQuestionsModel(root: root)
        for pass in 1...20 {
            await model.ask(meetingID: "original:one", question: "Who owns the launch?", transcript: "Maya owns the launch.", using: LocalQuestions(complete: { _, _ in
                await model.cancel()
                return MeetingAnswer(text: "Cancelled", quotes: ["Maya owns the launch."])
            }))
            #expect(!model.busy)
            await model.ask(meetingID: "original:one", question: "Question \(pass)", transcript: "Maya owns the launch.", using: LocalQuestions(complete: { _, _ in
                MeetingAnswer(text: "Maya owns the launch.", quotes: ["Maya owns the launch."])
            }))
            #expect(model.entries.count == pass)
            #expect(model.error == nil)
        }
        let reopened = MeetingQuestionsModel(root: root)
        await reopened.load("original:one")
        #expect(reopened.entries.count == 20)
        #expect(reopened.entries.allSatisfy { $0.answer.text != "Cancelled" })
    }

    @Test func answersRequireExactSupportingQuotesAndPersistWithoutChangingOtherMeetings() async throws {
        let service = LocalQuestions(complete: { question, evidence in
            #expect(question == "Who owns the launch?")
            #expect(evidence.contains("Maya owns the launch."))
            return MeetingAnswer(text: "Maya owns the launch.", quotes: ["Maya owns the launch."])
        })
        let answer = try await service.answer("Who owns the launch?", transcript: "Maya owns the launch. The date is undecided.")
        #expect(answer.quotes == ["Maya owns the launch."])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingAnswers(root: root)
        try await store.append(meetingID: "original:one", question: "Who owns the launch?", answer: answer)
        let reopened = MeetingAnswers(root: root)
        #expect(try await reopened.read(meetingID: "original:one").first?.answer == answer)
        #expect(try await reopened.read(meetingID: "native:one").isEmpty == true)
    }
}

private final class NotesTemplateProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        #expect(request.url?.host == "127.0.0.1")
        #expect(payload?["think"] as? Bool == false)
        #expect(payload?["prompt"] as? String == "A synthetic customer discussion.")
        #expect((payload?["system"] as? String)?.contains("Customer needs, Objections, Commitments, Follow-up") == true)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let data = try! JSONSerialization.data(withJSONObject: ["response": "## Customer needs\nA clearer process."])
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
