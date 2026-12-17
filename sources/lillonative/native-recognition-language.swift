import Foundation
import SwiftUI
import LilloCore

/// A small synchronized preference snapshot avoids legacy-file reads or actor
/// hops during live recognition. The original settings file stays read-only.
final class NativeRecognitionLanguagePreference: @unchecked Sendable {
    static let key = "nativeTranscriptionLanguage"
    static let codes = ["auto", "zh", "zh-Hans", "zh-Hant", "en", "yue", "ja", "ko"]
    static let shared = NativeRecognitionLanguagePreference(defaults: .standard,
        legacy: try? Data(contentsOf: LibraryStore.productionDirectory.appendingPathComponent("settings_store.json")))
    private let lock = NSLock()
    private let defaults: UserDefaults
    private var stored: String
    init(defaults: UserDefaults, legacy: Data? = nil) {
        self.defaults = defaults
        let object = legacy.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let settings = object?["settings"] as? [String: Any] ?? object
        let candidate = defaults.string(forKey: Self.key) ?? settings?["selected_language"] as? String ?? "auto"
        stored = Self.codes.first { $0.lowercased() == candidate.lowercased() } ?? "auto"
    }
    var value: String { lock.lock(); defer { lock.unlock() }; return stored }
    @discardableResult func set(_ code: String) -> Bool {
        guard Self.codes.contains(code) else { return false }
        lock.lock(); defer { lock.unlock() }
        stored = code; defaults.set(code, forKey: Self.key)
        return true
    }
}

@MainActor
final class NativeRecognitionLanguageSettings: ObservableObject {
    static let shared = NativeRecognitionLanguageSettings(preference: .shared, unavailable: {
        if NativeModelSettings.shared.preparing != nil { return "Finish preparing the model before changing language." }
        return NativeModelRuntime.live().unavailableReason()?.replacingOccurrences(of: "switching models", with: "changing language")
    })
    @Published private(set) var language: String
    @Published private(set) var error: String?
    private let preference: NativeRecognitionLanguagePreference
    private let unavailable: () -> String?
    init(preference: NativeRecognitionLanguagePreference, unavailable: @escaping () -> String? = { nil }) {
        self.preference = preference; self.unavailable = unavailable; language = preference.value
    }
    func select(_ code: String) {
        guard code != language else { return }
        if let reason = unavailable() { error = reason; return }
        guard preference.set(code) else { error = "This language is not supported by SenseVoice."; return }
        language = code; error = nil
    }
}

struct NativeRecognitionLanguageView: View {
    @ObservedObject var model: NativeRecognitionLanguageSettings = .shared
    private var options: [(String, String)] {
        [("auto", "Auto")] + NativeRecognitionLanguagePreference.codes.filter { $0 != "auto" }
            .map { ($0, NativeModelCatalog.languageLabel($0)) }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }
    var body: some View {
        NativeSettingsGroup(title: "SenseVoice Settings") {
            NativeSettingRow(title: "Language", description: "Select the language for speech recognition. Auto detects the language automatically; choosing a specific language can improve recognition for that language.", descriptionAsHelp: true) {
                NativeChoice(title: "Speech recognition language", selection: Binding(get: { model.language }, set: { model.select($0) }), options: options, fixedWidth: 210)
            }
            if let error = model.error { Text(error).font(NativeTypography.caption).foregroundStyle(.orange).padding(16) }
        }
    }
}
