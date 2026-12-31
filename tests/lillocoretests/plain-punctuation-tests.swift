import Testing
@testable import LilloCore

@Suite struct PlainPunctuationTests {
    @Test func emDashesNeverReachTheOutput() {
        for (input, expected) in [
            ("It works — finally.", "It works, finally."),
            ("It works—finally.", "It works, finally."),
            ("The plan – if it holds – is good.", "The plan, if it holds, is good."),
            ("Wait, — no.", "Wait, no."),
            ("Really? — Yes.", "Really? Yes."),
            ("I was going to—", "I was going to"),
            ("I was going to —\nNext line", "I was going to\nNext line"),
            ("— First\n— Second", "- First\n- Second"),
            ("  – Nested", "  - Nested"),
            ("Pages 10—20", "Pages 10-20"),
            ("(maybe—)", "(maybe)"),
            ("“—so I left”", "“so I left”"),
            ("One —— two ― three", "One, two, three")
        ] {
            #expect(PlainPunctuation.clean(input) == expected)
        }
    }
    @Test func ordinaryTextIsUntouched() {
        for text in ["A well-known co-op, 9–5 daily.", "npm run build -- --watch", "- one\n- two", "2 - 1 = 1", "", "Café 🎉\n\nend"] {
            #expect(PlainPunctuation.clean(text) == text)
        }
    }
    @Test func answersLoseDashesButQuotesStayExact() async throws {
        let questions = LocalQuestions(complete: { _, _ in MeetingAnswer(text: "Friday — at noon.", quotes: ["ship it — Friday"]) })
        let answer = try await questions.answer("When?", transcript: "We ship it — Friday at noon.")
        #expect(answer.text == "Friday, at noon.")
        #expect(answer.quotes == ["ship it — Friday"])
        #expect(try await LocalNotes(generate: { _ in "Budget — approved" }).notes(from: "x") == "Budget, approved")
    }
}
