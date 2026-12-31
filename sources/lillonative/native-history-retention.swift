import SwiftUI
import LilloCore

@MainActor
final class NativeHistoryRetentionSettings: ObservableObject {
    static let shared = NativeHistoryRetentionSettings(legacy: try? Data(contentsOf: LibraryStore.productionDirectory.appendingPathComponent("settings_store.json")))
    private let defaults: UserDefaults
    @Published var limit: Int { didSet {
        let bounded = min(1000, max(0, limit))
        if limit != bounded { limit = bounded }
        cleanup?.cancel(); defaults.set(limit, forKey: "nativeHistoryLimit")
    } }
    @Published var period: HistoryRetentionPeriod { didSet { cleanup?.cancel(); defaults.set(period.rawValue, forKey: "nativeHistoryRetention") } }
    @Published private(set) var error: String?
    private var running = false
    private var cleanup: Task<Int, Error>?
    init(defaults: UserDefaults = .standard, legacy: Data? = nil) {
        self.defaults = defaults
        let object = legacy.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let settings = object?["settings"] as? [String: Any] ?? object
        limit = min(1000, max(0, defaults.object(forKey: "nativeHistoryLimit") as? Int ?? settings?["history_limit"] as? Int ?? 5))
        // Legacy auto-delete preferences must not silently authorize native cleanup.
        period = defaults.string(forKey: "nativeHistoryRetention").flatMap(HistoryRetentionPeriod.init(rawValue:)) ?? .never
    }
    func label(_ value: HistoryRetentionPeriod) -> String {
        switch value {
        case .never: "Never"
        case .preserveLimit: "Keep latest \(min(1000, max(0, limit)))"
        case .days3: "After 3 days"
        case .weeks2: "After 2 weeks"
        case .months3: "After 3 months"
        }
    }
    func cleanIfIdle() async {
        let meetings = NativeMeetingModel.shared
        guard Bundle.main.bundleIdentifier == "ca.theliminals.lillo.portfolio", period != .never, !running,
              NativeRecordingModel.shared.phase == .idle,
              NativeHistoryRetry.shared.activeID == nil, NativeHistoryPlayback.shared.activeID == nil,
              meetings.activeID == nil, meetings.processingID == nil, meetings.pendingIDs.isEmpty,
              !meetings.starting, !meetings.stopping else { return }
        let root = LibraryStore.productionDirectory.appendingPathComponent("native-recordings")
        running = true; defer { running = false }
        do {
            let policy = period, count = min(1000, max(0, limit))
            let work = Task {
                let history = NativeHistory(root: root)
                let library = LibraryStore()
                let editStore = HistoryEdits()
                let edits = try await editStore.snapshot()
                let originalFavourites = try await library.dictationFavourites()
                let native = try await history.records()
                var legacy: [DictationRecord] = [], offset = 0
                while true {
                    let page = try await library.dictations(limit: 500, offset: offset)
                    legacy.append(contentsOf: page)
                    if page.count < 500 { break }
                    offset += page.count
                }
                func saved(_ id: String) -> Bool { edits[id]?.favourite ?? originalFavourites[id] ?? false }
                let visibleItems = native.map { record in
                    let id = "native:" + record.id.uuidString
                    return HistoryRetentionItem(id: id, created: record.created, saved: saved(id))
                }.filter { edits[$0.id]?.removed != true } + legacy.map { record in
                    let id = "legacy:\(record.id)"
                    return HistoryRetentionItem(id: id, created: Date(timeIntervalSince1970: record.timestamp), saved: saved(id))
                }.filter { edits[$0.id]?.removed != true }
                let planned = Set(policy.removalIDs(visibleItems, limit: count, now: Date()))
                let alreadyRemovedNative = native.compactMap { record -> String? in
                    let id = "native:" + record.id.uuidString
                    return edits[id]?.removed == true && !saved(id) ? id : nil
                }
                try Task.checkCancellation()
                // Something saved while the library was being read must stay.
                let latest = try await editStore.snapshot()
                let allRemovalIDs = planned.union(alreadyRemovedNative).filter { latest[$0]?.favourite != true }
                let nativeIDs = Set(allRemovalIDs.compactMap { id -> UUID? in
                    guard id.hasPrefix("native:") else { return nil }
                    return UUID(uuidString: String(id.dropFirst(7)))
                })
                var changed = try await history.recycle(ids: nativeIDs) { url in
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
                for id in allRemovalIDs.sorted() where id.hasPrefix("legacy:") {
                    try Task.checkCancellation()
                    _ = try await editStore.update(id: id, removed: true)
                    changed += 1
                }
                return changed
            }
            cleanup = work
            defer { cleanup = nil }
            _ = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            error = nil
        } catch is CancellationError { return }
        catch { self.error = "Recording cleanup stopped: \(error.localizedDescription)" }
    }
}

struct NativeHistoryRetentionView: View {
    @ObservedObject private var model = NativeHistoryRetentionSettings.shared
    var body: some View {
        NativeSettingsGroup(title: "History") {
            NativeSettingRow(title: "History Limit", description: "Keep this many recent recordings. Saved recordings are always kept.", descriptionAsHelp: true) {
                HStack(spacing: 6) {
                    TextField("Entries", value: $model.limit, format: .number).textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing).frame(width: 48).accessibilityLabel("History limit")
                    Stepper("History limit", value: $model.limit, in: 0...1000).labelsHidden().controlSize(.mini)
                    Text("entries").font(NativeTypography.caption)
                }
            }
            NativeDivider()
            NativeSettingRow(title: "Auto-Delete Recordings", description: "Move expired native recordings to macOS Trash and hide older imported history without changing its original database. Saved recordings are kept. Cleanup runs while Lillo is idle.", descriptionAsHelp: true) {
                NativeChoice(title: "Recording retention", selection: $model.period,
                    options: HistoryRetentionPeriod.allCases.map { ($0, model.label($0)) })
            }
            if let error = model.error { NativeNotice(error).padding(NativeCardLayout.insets) }
        }
    }
}
