import Foundation

/// A pure lifecycle: no global key registration, audio, clipboard or late callbacks.
/// Persistence/insertion adapters will be wired only after their migration tests exist.
public struct DictationSession: Sendable {
    public enum Phase: String, Sendable { case idle, listening, polishing, pasting }
    public private(set) var phase: Phase = .idle
    public private(set) var token: UUID?
    public private(set) var recoverableText: String?
    private var original = ""

    public init() {}

    @discardableResult
    public mutating func begin() -> UUID? {
        guard phase == .idle else { return nil }
        let value = UUID()
        token = value
        original = ""
        phase = .listening
        return value
    }

    public mutating func recognized(_ text: String, for operation: UUID) {
        guard token == operation, phase == .listening else { return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            cancel()
            return
        }
        original = text
        phase = .polishing
    }

    public mutating func polished(_ text: String?, for operation: UUID) -> String? {
        guard token == operation, phase == .polishing else { return nil }
        let clean = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let output = clean.flatMap { $0.isEmpty ? nil : $0 } ?? original
        recoverableText = output
        phase = .pasting
        return output
    }

    public mutating func skipPolishing(for operation: UUID) -> String? {
        polished(nil, for: operation)
    }

    public mutating func insertionFinished(for operation: UUID) {
        guard token == operation, phase == .pasting else { return }
        phase = .idle
        token = nil
        original = ""
    }

    public mutating func cancel() {
        phase = .idle
        token = nil
        original = ""
    }

    /// Longest wait after release. Local cleanup writes roughly 25 words a second,
    /// so a fixed limit would always abandon a long passage.
    public static func polishingBudget(wordCount: Int) -> Duration {
        if wordCount <= 10 { return .seconds(wordCount <= 5 ? 1 : 2) }
        return .milliseconds(min(8000, max(4000, 2000 + 70 * wordCount)))
    }
}
