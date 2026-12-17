import AppKit
import LilloCore

@MainActor
final class NativeCopyCommands {
    enum Kind { case dictation, meeting }
    static let shared = NativeCopyCommands()
    private let read: (Kind) async -> String
    private let write: (String) -> Bool
    private var generation = 0

    init(read: @escaping (Kind) async -> String = { kind in
        let store = LastTranscriptStore()
        return kind == .dictation ? await store.dictation() : await store.meeting()
    }, write: @escaping (String) -> Bool = { text in
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString(text, forType: .string)
    }) { self.read = read; self.write = write }

    @discardableResult func copy(_ kind: Kind) async throws -> Int {
        generation += 1
        let token = generation
        let text = await read(kind)
        try Task.checkCancellation()
        guard token == generation else { throw CancellationError() }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure("No saved transcript is available to copy") }
        guard write(text) else { throw Failure("macOS did not accept the clipboard update") }
        return text.count
    }
    func cancelPending() { generation += 1 }
    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
