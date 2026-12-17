import SwiftUI
import LilloCore

struct NativeHistoryEntry: Identifiable {
    let id: String
    let date: Date
    let text: String
    let audio: URL?
    let legacyID: Int64?
    init(_ value: NativeHistoryRecord) {
        id = "native:" + value.id.uuidString; date = value.created; text = value.text
        audio = value.audio; legacyID = nil
    }
    init(_ value: DictationRecord) {
        id = "legacy:\(value.id)"; date = Date(timeIntervalSince1970: value.timestamp)
        text = value.text; audio = nil; legacyID = value.id
    }
}

@MainActor final class NativeHistoryActions: ObservableObject {
    @Published private(set) var edits: [String: HistoryEdit] = [:]
    @Published private(set) var originalFavourites: [String: Bool] = [:]
    @Published private(set) var busy: Set<String> = []
    @Published var showRemoved = false
    @Published var savedOnly = false
    @Published private(set) var lastRemoved: String?
    @Published var error: String?
    let directory: URL
    private let store: HistoryEdits
    private let original: LibraryStore
    init(directory: URL) { self.directory = directory; store = HistoryEdits(directory: directory); original = LibraryStore(directory: directory) }
    func load() async {
        do { edits = try await store.snapshot(); originalFavourites = try await original.dictationFavourites(); error = nil }
        catch { self.error = "History preferences could not be read. \(error.localizedDescription)" }
    }
    func favourite(_ id: String) -> Bool { edits[id]?.favourite ?? originalFavourites[id] ?? false }
    func entries(native: [NativeHistoryRecord], legacy: [DictationRecord]) -> [NativeHistoryEntry] {
        (native.map(NativeHistoryEntry.init) + legacy.map(NativeHistoryEntry.init))
            .filter { (edits[$0.id]?.removed ?? false) == showRemoved && (!savedOnly || favourite($0.id)) }
            .sorted { $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date }
    }
    func update(_ id: String, favourite: Bool? = nil, removed: Bool? = nil) async {
        guard !busy.contains(id) else { return }
        busy.insert(id); defer { busy.remove(id) }
        do {
            edits = try await store.update(id: id, favourite: favourite, removed: removed)
            if removed == true { lastRemoved = id }
            else if removed == false && lastRemoved == id { lastRemoved = nil }
            error = nil
        } catch { self.error = "History change was not saved. \(error.localizedDescription)" }
    }
}

struct NativeHistoryRowActions: View {
    let entry: NativeHistoryEntry
    @ObservedObject var actions: NativeHistoryActions
    @ObservedObject private var retry = NativeHistoryRetry.shared
    var body: some View {
        HStack(spacing: 6) {
            Button {
                if retry.activeID == entry.id { retry.cancel() }
                else { retry.start(entry, directory: actions.directory) }
            } label: {
                Image(systemName: retry.activeID == entry.id ? "xmark" : "arrow.clockwise").frame(width: 24, height: 24)
            }.buttonStyle(NativePlainButtonStyle())
                .help(retry.activeID == entry.id ? "Cancel transcription" : "Transcribe again with selected model")
                .accessibilityLabel(retry.activeID == entry.id ? "Cancel transcription" : "Transcribe again")
                .disabled(retry.activeID != nil && retry.activeID != entry.id)
            NativeTranscriptCopyButton(text: actions.edits[entry.id]?.transcript ?? entry.text, iconOnly: true)
            Button { Task { await actions.update(entry.id, favourite: !actions.favourite(entry.id)) } } label: {
                Image(systemName: actions.favourite(entry.id) ? "star.fill" : "star").frame(width: 24, height: 24)
            }.buttonStyle(NativePlainButtonStyle()).help(actions.favourite(entry.id) ? "Unsave" : "Save recording")
                .accessibilityLabel(actions.favourite(entry.id) ? "Unsave recording" : "Save recording")
            Button { Task { await actions.update(entry.id, removed: !actions.showRemoved) } } label: {
                Image(systemName: actions.showRemoved ? "arrow.uturn.backward" : "trash").frame(width: 24, height: 24)
            }.buttonStyle(NativePlainButtonStyle()).help(actions.showRemoved ? "Restore" : "Remove from history")
                .accessibilityLabel(actions.showRemoved ? "Restore recording" : "Remove from history")
        }.disabled(actions.busy.contains(entry.id))
    }
}
