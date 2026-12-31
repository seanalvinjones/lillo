import Foundation
import Testing
@testable import LilloCore

struct ProgressivePolisherTests {
    private static let first = "Please send the revised launch plan to Maya and the whole design team."
    private static let second = "Then book the large room for our review on Friday"

    @Test func correctionsStayWithTheSentenceTheyChange() {
        #expect(TranscriptPassages.split("\(Self.first) \(Self.second)") == [Self.first + " ", Self.second])
        #expect(TranscriptPassages.split(Self.first + " Then book") == [Self.first + " ", "Then book"])
        for repair in ["Actually, make that the marketing team and copy Leo too.", "No, wait, send it to Leo before lunch today please.",
                       "Oh sorry, I meant the marketing team on the second floor.", "Can you make it the marketing team over in Leeds?"] {
            #expect(TranscriptPassages.split("\(Self.first) \(repair)").count == 1, "\(repair)")
        }
        let title = "Please send the revised launch plan and all of the notes to Dr. Jones before the end of the day tomorrow"
        #expect(TranscriptPassages.split(title) == [title])
        let mixed = "\(Self.first)  \(Self.second)\n\nWhat time is it in Tokyo right now, and is Priya already awake? Yes."
        #expect(TranscriptPassages.split(mixed).joined() == mixed)
    }

    @Test func aLateCorrectionReplacesTheEarlierCleanup() async throws {
        let calls = Calls()
        let polisher = ProgressivePolisher { await calls.add($0); return $0.uppercased() }
        await polisher.observe(Self.first)
        try await calls.wait(for: 1)
        let corrected = Self.first + " Actually, make that Leo."
        let result = try await polisher.finish(corrected)
        #expect(result.text == corrected.uppercased())
        #expect(await calls.texts == [Self.first, corrected])
    }

    @Test func onlyPlainCleanupPromptsAreSplit() {
        #expect(ProgressivePolisher.supports(nil))
        #expect(ProgressivePolisher.supports(PolishingPrompt.standard.prompt))
        #expect(!ProgressivePolisher.supports("Turn this into a friendly email. ${output}"))
        #expect(!ProgressivePolisher.supports("Summarize as bullets, keep the meaning."))
    }

    @Test func cleanedSpeechIsReusedAndOnlyTheRestIsSent() async throws {
        let calls = Calls()
        let polisher = ProgressivePolisher { await calls.add($0); return $0.uppercased() }
        let text = "\(Self.first) \(Self.second)"
        await polisher.observe(text)
        try await calls.wait(for: 1)
        let result = try await polisher.finish(text)
        #expect(result.text == text.uppercased() && !result.usedFallback)
        #expect(await calls.texts == [Self.first, Self.second])
    }

    @Test func changedTranscriptNeverUsesEarlierWork() async throws {
        let calls = Calls()
        let polisher = ProgressivePolisher { await calls.add($0); return $0.uppercased() }
        await polisher.observe("\(Self.first) \(Self.second)")
        try await calls.wait(for: 1)
        let result = try await polisher.finish("Something else entirely.")
        #expect(result.text == "SOMETHING ELSE ENTIRELY.")
    }

    @Test func deadlineKeepsFinishedPassagesAndEveryRemainingWord() async throws {
        let polisher = ProgressivePolisher { input in
            if input == Self.first { return "CLEANED." }
            try await Task.sleep(for: .seconds(30))
            return "too late"
        }
        let text = "\(Self.first) \(Self.second)"
        await polisher.observe(text)
        try await Task.sleep(for: .milliseconds(100))
        let result = try await polisher.finish(text, budget: .milliseconds(50))
        #expect(result.text == "CLEANED. " + Self.second && result.usedFallback)
    }

    @Test func releaseDuringARunningPassageWaitsForItOnce() async throws {
        let calls = Calls()
        let polisher = ProgressivePolisher { input in
            await calls.add(input); try await Task.sleep(for: .milliseconds(80)); return input.uppercased()
        }
        let text = "\(Self.first) \(Self.second)"
        await polisher.observe(text)
        try await calls.wait(for: 1)
        let result = try await polisher.finish(text)
        #expect(result.text == text.uppercased())
        #expect(await calls.texts.count == 2)
    }

    @Test func cancellationStopsTheRunningRequestAndProducesNoText() async throws {
        let calls = Calls()
        let polisher = ProgressivePolisher { input in
            await calls.add(input)
            do { try await Task.sleep(for: .seconds(30)) } catch { await calls.stopped(); throw error }
            return input
        }
        let text = "\(Self.first) \(Self.second)"
        await polisher.observe(text)
        try await calls.wait(for: 1)
        let finishing = Task { try await polisher.finish(text) }
        try await Task.sleep(for: .milliseconds(30))
        finishing.cancel()
        await #expect(throws: CancellationError.self) { try await finishing.value }
        for _ in 0..<200 where await calls.stops == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await calls.stops == 1)
        await polisher.observe(text + " And one more thing that arrives late after cancelling.")
        #expect(await calls.texts.count == 1)
    }

    @Test func repeatedFailuresStopRetryingWhileSpeaking() async throws {
        let calls = Calls()
        let polisher = ProgressivePolisher { await calls.add($0); throw URLError(.cannotConnectToHost) }
        var text = "\(Self.first) \(Self.second)"
        for _ in 0..<10 { text += " more"; await polisher.observe(text); try await Task.sleep(for: .milliseconds(10)) }
        #expect(await calls.texts.count == 3)
        #expect(try await polisher.finish(text).text == text)
    }

    /// Real local model, synthetic speech delivered at speaking pace.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_PROGRESSIVE_SMOKE"] == "1"))
    func realSpeechPaceCleanup() async throws {
        let instructions = ProcessInfo.processInfo.environment["LILLO_PROGRESSIVE_PROMPT"]
        try await LocalPolisher.warmUp(instructions: instructions ?? PolishingPrompt.standard.prompt)
        let configured = ProviderPolisher(configuration: PolishingConfiguration(), key: "")
        let inputs = [
            "Hey, can you remind me to call the dentist at two, no, three tomorrow?",
            "The invoice is for Acme. Sorry, for Bolt. Please send it today.",
            "They was going to review it but but nobody have the time.",
            "Um so I was looking at the signup page and and it feels a bit slow. I think the images is too large. We should compress them before Thursday. Actually, make that Wednesday, because the demo is on Thursday. Then can you ask Nina to check the the copy on the pricing page, I mean the checkout page, and tell her there is no rush. After that we should talk about the newsletter and who is writing it.",
            "Yesterday I spoke with the landlord about the lease and he said the rent is going up by five percent. We have until the end of March to decide. I told him we would let him know by the tenth, no wait, the fifteenth. The office is nice but the heating don't work very well and the the elevator is always broken. So I think we should look at two or three other places before we sign anything.",
        ]
        for input in inputs {
            let polisher = ProgressivePolisher { try await configured.generate($0, instructions: instructions) }
            let words = input.split(separator: " ")
            if words.count > 20 {
                for end in stride(from: 3, to: words.count, by: 3) {
                    await polisher.observe(words[..<end].joined(separator: " "))
                    try await Task.sleep(for: .milliseconds(1100))
                }
            }
            let released = ContinuousClock.now
            let result = try await polisher.finish(input)
            print("SMOKE words=\(words.count) wait=\(released.duration(to: .now)) fallback=\(result.usedFallback) | \(result.text)")
            #expect(!result.usedFallback)
        }
    }
}

private actor Calls {
    var texts: [String] = [], stops = 0
    func add(_ text: String) { texts.append(text) }
    func stopped() { stops += 1 }
    func wait(for count: Int) async throws {
        for _ in 0..<400 where texts.count < count { try await Task.sleep(for: .milliseconds(5)) }
        #expect(texts.count == count)
    }
}
