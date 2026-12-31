import AppKit

@MainActor
final class NativeClipboardTransfer {
    typealias Snapshot = [[(String, Data)]]
    struct Runtime {
        var revision: () -> Int
        var snapshot: () -> Snapshot
        var writeText: (String, Bool) -> Bool
        var restore: (Snapshot) -> Void
        var schedule: (@escaping @MainActor () -> Void) -> Void
        static let temporaryMarks = ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType"]
        static var live: Self {
            let board = NSPasteboard.general
            return Self(revision: { board.changeCount }, snapshot: {
                board.pasteboardItems?.map { item in
                    item.types.compactMap { type in item.data(forType: type).map { (type.rawValue, $0) } }
                } ?? []
            }, writeText: { text, temporary in
                board.clearContents()
                guard board.setString(text, forType: .string) else { return false }
                // Clipboard managers skip marked items, so a passing dictation is not kept or synced.
                if temporary { for mark in Self.temporaryMarks { board.setString("", forType: .init(mark)) } }
                return true
            }, restore: { previous in
                board.clearContents()
                let items = previous.map { values in
                    let item = NSPasteboardItem()
                    for (type, data) in values { item.setData(data, forType: .init(type)) }
                    return item
                }
                if !items.isEmpty { board.writeObjects(items) }
            }, schedule: { action in
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    action()
                }
            })
        }
    }
    private let runtime: Runtime
    private var pending: (id: UUID, revision: Int, original: Snapshot)?
    init(runtime: Runtime = .live) { self.runtime = runtime }
    func prepare(_ text: String, keep: Bool) -> Bool {
        // A rapid second paste must retain the user's original clipboard,
        // not the first dictation that is temporarily occupying it.
        let previous = pending.flatMap { $0.revision == runtime.revision() ? $0.original : nil } ?? runtime.snapshot()
        pending = nil
        guard runtime.writeText(text, !keep) else { runtime.restore(previous); return false }
        let revision = runtime.revision()
        if !keep {
            let id = UUID()
            pending = (id, revision, previous)
            runtime.schedule { [weak self] in
                guard let self, let saved = self.pending, saved.id == id else { return }
                self.pending = nil
                guard self.runtime.revision() == saved.revision else { return }
                self.runtime.restore(saved.original)
            }
        }
        return true
    }
}
