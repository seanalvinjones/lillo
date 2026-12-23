import SwiftUI
import AppKit
import LilloCore

@MainActor
final class NativeWritingSettingsModel: ObservableObject {
    @Published var preferences = WritingPreferences()
    @Published private(set) var loaded = false
    @Published private(set) var saving = false
    @Published var error: String?
    @Published private(set) var savedPreferences: WritingPreferences?
    let directory: URL
    private let store: WritingPreferencesStore
    private var basePreferences: WritingPreferences?
    init(directory: URL = LibraryStore.productionDirectory) { self.directory = directory; store = WritingPreferencesStore(directory: directory) }
    func load(force: Bool = false) async {
        guard !loaded || force else { return }
        do { preferences = try await store.load(); basePreferences = preferences; loaded = true; error = nil }
        catch { self.error = "Writing preferences could not be read. Existing files are unchanged. \(error.localizedDescription)" }
    }
    func save(_ value: WritingPreferences) async {
        guard loaded, !saving else { return }
        saving = true
        defer { saving = false }
        do { try await store.save(value, expected: basePreferences); preferences = value; basePreferences = value; error = nil; savedPreferences = value }
        catch { self.error = "Writing preferences could not be saved. \(error.localizedDescription)" }
    }
}

struct NativeWritingSettingsView: View {
    var vocabularyOnly = false
    @StateObject private var model: NativeWritingSettingsModel
    init(model: NativeWritingSettingsModel = NativeWritingSettingsModel(), expanded: Bool = false, vocabularyOnly: Bool = false) {
        self.vocabularyOnly = vocabularyOnly
        _model = StateObject(wrappedValue: model)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            if let error = model.error {
                Text(error).font(NativeTypography.caption).foregroundStyle(.orange).textSelection(.enabled)
                if !model.loaded { Button("Try again") { Task { await load() } } }
                else { Button("Reload saved preferences") { Task { await model.load(force: true) } } }
            }
            if model.loaded {
                if !vocabularyOnly {
                NativeSettingsGroup(title: "Polishing") {
                    NativeSettingRow(title: "Polish dictation") {
                        Toggle("Polish dictation", isOn: Binding(get: { model.preferences.polishingEnabled }, set: { enabled in
                            var value = model.preferences; value.polishingEnabled = enabled
                            Task { await model.save(value) }
                        })).toggleStyle(NativeToggleStyle(showsLabel: false)).disabled(model.saving)
                    }
                    NativeDivider()
                    NativeProviderSettings(directory: model.directory)
                }
                NativePromptSettings(model: model)
                }
                if vocabularyOnly {
                NativeVocabularyEditor(model: model)
                }
            }
        }.disabled(model.saving).task { await load() }
    }
    private func load() async { await model.load() }
}
