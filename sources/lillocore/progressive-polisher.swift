import Foundation

/// Splits a transcript where its parts can be cleaned in separate requests.
enum TranscriptPassages {
    /// Words after a full stop that are checked for a correction reaching back over it.
    static let lookahead = 8
    static let minimumWords = 12

    private static let abbreviations: Set<String> = ["mr", "mrs", "ms", "dr", "st", "vs", "etc", "e.g", "i.e", "prof", "jr", "sr", "no", "approx"]
    private static let opening = #"(?i)^\W*((oh|um|uh|so|and|or|but|well|okay|ok|yeah)\W+){0,2}(actually|no|nope|not|wait|sorry|scratch|never\s?mind|i mean|i meant|correction|rather|forget|instead)\b"#
    private static let nearby = #"(?i)\b(make (that|it)|change (that|it)|scratch that|i meant|instead|no,? wait|or rather|never\s?mind)\b"#

    /// Splits text into passages that join back to exactly the same text. Only the
    /// last can be unfinished. More speech never moves an earlier split, except that
    /// a correction joins the passage before it.
    static func split(_ text: String) -> [String] {
        var passages: [String] = []
        var start = text.startIndex, wordStart = start, index = start
        var words = 0, inWord = false
        while index < text.endIndex {
            let character = text[index], next = text.index(after: index)
            if character.isWhitespace { inWord = false; index = next; continue }
            if !inWord { inWord = true; words += 1; wordStart = index }
            index = next
            guard words >= minimumWords, ".?!".contains(character), next < text.endIndex, text[next].isWhitespace else { continue }
            let word = text[wordStart..<next].dropLast().lowercased()
            if character == ".", abbreviations.contains(word) || word.count < 2 { continue }
            let following = text[next...].split(maxSplits: lookahead, whereSeparator: \.isWhitespace).prefix(lookahead)
            if reachesBack(following.joined(separator: " ")) { continue }
            while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
            passages.append(String(text[start..<index]))
            start = index; words = 0; inWord = false
        }
        if start < text.endIndex { passages.append(String(text[start...])) }
        return passages
    }

    static func isFinished(_ passage: String) -> Bool {
        guard let last = passage.last(where: { !$0.isWhitespace }) else { return false }
        return ".?!".contains(last) && passage.split(whereSeparator: \.isWhitespace).count >= minimumWords
    }

    private static func reachesBack(_ words: String) -> Bool {
        [opening, nearby].contains { words.range(of: $0, options: .regularExpression) != nil }
    }
}

/// Cleans each passage as soon as it is spoken. Results are kept by their exact
/// original words, so one is used only if the final transcript still contains that
/// passage; anything unfinished at the deadline keeps its original wording.
/// One instance serves one dictation and never pastes or saves anything itself.
public actor ProgressivePolisher {
    private struct Active { let raw: String, task: Task<String, any Error> }
    private static let maximumFailures = 3

    private let prepare: @Sendable (String) -> String
    private let generate: LocalPolisher.Generate
    private var cleaned: [String: String] = [:]
    private var active: Active?
    private var latest = ""
    private var failures = 0
    private var closed = false

    /// - Parameter prepare: the same word corrections applied to the final transcript.
    public init(prepare: @escaping @Sendable (String) -> String = { $0 }, generate: @escaping LocalPolisher.Generate) {
        self.prepare = prepare; self.generate = generate
    }

    public static func supports(_ instructions: String?) -> Bool { PolishingPrompt.isPlainCleanup(instructions) }

    /// Accepts the cumulative live transcript. Returns without waiting for cleanup.
    public func observe(_ transcript: String) {
        // Deliveries are independent tasks, so an older one can arrive last.
        guard !closed, transcript.count > latest.count else { return }
        latest = transcript
        advance()
    }

    private func advance() {
        guard !closed, failures < Self.maximumFailures else { return }
        let passages = TranscriptPassages.split(prepare(Self.trimmed(latest)))
            .filter(TranscriptPassages.isFinished).map(Self.trimmed)
        if let running = active {
            guard !passages.contains(running.raw) else { return }
            // A correction joined this passage; its result can no longer be used.
            running.task.cancel(); active = nil
        }
        guard let raw = passages.first(where: { cleaned[$0] == nil }) else { return }
        let generate = generate
        let task = Task { try await generate(raw) }
        active = Active(raw: raw, task: task)
        Task { self.complete(raw, task: task, with: await task.result) }
    }

    private func complete(_ raw: String, task: Task<String, any Error>, with result: Result<String, any Error>) {
        guard let running = active, running.task == task else { return }
        active = nil
        if let text = try? result.get(), !Self.trimmed(text).isEmpty {
            cleaned[raw] = Self.trimmed(text)
            advance()
        } else { failures += 1 }
    }

    public func finish(_ transcript: String, budget: Duration? = nil) async throws -> PolishResult {
        closed = true
        var running = active
        active = nil
        defer { running?.task.cancel() }
        try Task.checkCancellation()
        let passages = TranscriptPassages.split(Self.trimmed(transcript))
        if let started = running, !passages.contains(where: { Self.trimmed($0) == started.raw }) {
            started.task.cancel(); running = nil
        }
        let words = passages.filter { cleaned[Self.trimmed($0)] == nil }
            .reduce(0) { $0 + $1.split(whereSeparator: \.isWhitespace).count }
        let deadline = ContinuousClock.now + (budget ?? DictationSession.polishingBudget(wordCount: words))
        var output = "", usedFallback = false
        for passage in passages {
            let raw = Self.trimmed(passage), space = passage.reversed().prefix(while: \.isWhitespace).reversed()
            let remaining = ContinuousClock.now.duration(to: deadline)
            if let text = cleaned[raw] { output += text }
            else if remaining <= .zero { output += raw; usedFallback = true }
            else {
                let started = running?.raw == raw ? running?.task : nil
                let generate = generate
                let result = try await LocalPolisher(generate: { input in
                    if let started { return try await started.value }
                    return try await generate(input)
                }).polish(raw, budget: remaining)
                // The deadline abandons only its wait; the request must stop too.
                if result.usedFallback { started?.cancel(); usedFallback = true }
                output += result.text
            }
            output += String(space)
        }
        return PolishResult(text: output, usedFallback: usedFallback)
    }

    public func cancel() {
        closed = true
        active?.task.cancel()
        active = nil
        cleaned = [:]
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
