import Foundation

public struct LibraryAnswerSource: Codable, Sendable, Equatable {
    public let meeting_id: String
    public let title: String
    public let quote: String
}

public struct LibraryAnswer: Codable, Sendable {
    public let answer: String
    public let sources: [LibraryAnswerSource]
    public let scope: String
    public let has_more: Bool
}

/// Read-only retrieval across original and native meetings; never rewrites history.
public actor LibraryQuestions {
    private let library: LibraryStore
    private let meetings: NativeMeetings
    private let edits: LibraryEdits
    private let questions: LocalQuestions
    public init(directory: URL = LibraryStore.productionDirectory, questions: LocalQuestions = LocalQuestions()) {
        library = LibraryStore(directory: directory)
        meetings = NativeMeetings(root: directory.appendingPathComponent("native-meetings"))
        edits = LibraryEdits(root: directory.appendingPathComponent("native-library-edits"))
        self.questions = questions
    }
    public func answer(_ question: String) async throws -> LibraryAnswer {
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, question.count <= 2000 else { throw QuestionError.invalidQuestion }
        let ignored: Set<String> = ["the", "and", "for", "what", "who", "when", "where", "does", "did", "was", "were", "this", "that", "with", "about", "meeting", "meetings"]
        let allTerms = question.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 2 && !ignored.contains($0) }
        var terms: [String] = []
        for term in allTerms where !terms.contains(term) { terms.append(term) }
        guard !terms.isEmpty else { throw Failure("Include a specific topic or name to find meeting evidence") }
        var more = terms.count > 8
        terms = Array(terms.prefix(8))
        struct Candidate {
            let id: String, title: String, date: String
            var score: Int
            let nativeText: String?
        }
        let titles = try await edits.titles(), removed = try await edits.removedIDs()
        var candidates: [String: Candidate] = [:]
        for term in terms {
            try Task.checkCancellation()
            let matches = try await library.searchMeetings(query: term, titles: titles, limit: 31)
            more = more || matches.count > 30
            for match in matches.prefix(30) where !removed.contains(match.id) {
                if candidates[match.id] != nil { candidates[match.id]?.score += 1 }
                else { candidates[match.id] = Candidate(id: match.id, title: match.title, date: match.createdAt, score: 1, nativeText: nil) }
            }
        }
        for meeting in try await meetings.records() {
            try Task.checkCancellation()
            let text = meeting.transcript
            let score = terms.filter { (meeting.title + " " + text).range(of: $0, options: .caseInsensitive) != nil }.count
            guard score > 0 else { continue }
            let id = "native:" + meeting.id.uuidString
            candidates[id] = Candidate(id: id, title: meeting.title, date: meeting.created.formatted(.iso8601), score: score, nativeText: text)
        }
        let ranked = candidates.values.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return ($0.date, $0.id) > ($1.date, $1.id)
        }
        more = more || ranked.count > 8
        var evidence: [LibraryAnswerSource] = []
        for candidate in ranked {
            try Task.checkCancellation()
            if evidence.count == 8 { break }
            let transcript: String
            if let text = candidate.nativeText { transcript = text }
            else { transcript = try await library.transcript(meetingID: candidate.id) }
            guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            // Center on the earliest matching topic instead of truncating the opening.
            let matches = terms.compactMap { transcript.range(of: $0, options: .caseInsensitive)?.lowerBound }
            let match = matches.min() ?? transcript.startIndex
            let start = transcript.index(match, offsetBy: -300, limitedBy: transcript.startIndex) ?? transcript.startIndex
            let end = transcript.index(start, offsetBy: 1200, limitedBy: transcript.endIndex) ?? transcript.endIndex
            evidence.append(LibraryAnswerSource(meeting_id: candidate.id, title: candidate.title, quote: String(transcript[start..<end])))
            more = more || start != transcript.startIndex || end != transcript.endIndex
        }
        let scope = "Selected excerpts from up to eight keyword-matched meetings, not the entire library."
        guard !evidence.isEmpty else {
            return LibraryAnswer(answer: "No matching transcript evidence found. Try a specific topic or name.", sources: [], scope: scope, has_more: more)
        }
        let context = evidence.enumerated().map { index, source in
            "[Meeting \(index + 1): \(source.title.prefix(120))]\n\(source.quote)"
        }.joined(separator: "\n\n[Separate meeting]\n\n")
        let answer = try await questions.answer(question, transcript: context)
        try Task.checkCancellation()
        var sources: [LibraryAnswerSource] = []
        for quote in answer.quotes {
            let matches = evidence.filter { $0.quote.contains(quote) }
            guard !matches.isEmpty else { throw QuestionError.unsupportedQuotes }
            for match in matches {
                let source = LibraryAnswerSource(meeting_id: match.meeting_id, title: match.title, quote: quote)
                if !sources.contains(source) { sources.append(source) }
            }
        }
        return LibraryAnswer(answer: answer.text, sources: sources, scope: scope, has_more: more)
    }
    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
