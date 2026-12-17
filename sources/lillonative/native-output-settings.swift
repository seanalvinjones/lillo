import SwiftUI
import LilloCore

@MainActor
final class NativeOutputSettings: ObservableObject {
    enum Method: String, CaseIterable {
        case clipboard = "ctrl_v", direct, none
        var label: String { switch self { case .clipboard: "Clipboard (Cmd+V)"; case .direct: "Direct"; case .none: "None" } }
    }
    enum Submit: String, CaseIterable, Identifiable {
        case off, enter, controlEnter = "ctrl_enter", commandEnter = "cmd_enter"
        var id: String { rawValue }
        var label: String {
            switch self { case .off: "Off"; case .enter: "Enter"; case .controlEnter: "Control + Enter"; case .commandEnter: "Command + Enter" }
        }
    }
    static let shared = NativeOutputSettings(legacy: try? Data(contentsOf:
        LibraryStore.productionDirectory.appendingPathComponent("settings_store.json")))
    private let defaults: UserDefaults
    @Published var method: Method { didSet { defaults.set(method.rawValue, forKey: "nativePasteMethod") } }
    @Published var keepClipboard: Bool { didSet { defaults.set(keepClipboard, forKey: "nativeKeepClipboard") } }
    @Published var trailingSpace: Bool { didSet { defaults.set(trailingSpace, forKey: "nativeTrailingSpace") } }
    @Published var autoSubmit: Submit { didSet { defaults.set(autoSubmit.rawValue, forKey: "nativeAutoSubmit") } }
    init(defaults: UserDefaults = .standard, legacy: Data?) {
        self.defaults = defaults
        let object = legacy.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let values = object?["settings"] as? [String: Any] ?? object
        method = Method(rawValue: defaults.string(forKey: "nativePasteMethod") ?? values?["paste_method"] as? String ?? "ctrl_v") ?? .clipboard
        keepClipboard = defaults.object(forKey: "nativeKeepClipboard") as? Bool ?? (values?["clipboard_handling"] as? String == "copy_to_clipboard")
        trailingSpace = defaults.object(forKey: "nativeTrailingSpace") as? Bool ?? values?["append_trailing_space"] as? Bool ?? false
        let imported: Submit = values?["auto_submit"] as? Bool == true
            ? Submit(rawValue: values?["auto_submit_key"] as? String ?? "enter") ?? .off : .off
        autoSubmit = defaults.string(forKey: "nativeAutoSubmit").flatMap(Submit.init(rawValue:)) ?? imported
    }
    func outputText(_ text: String) -> String {
        guard trailingSpace, let last = text.last, !last.isWhitespace else { return text }
        return text + " "
    }
}

struct NativeOutputSettingsView: View {
    @ObservedObject private var model = NativeOutputSettings.shared
    var body: some View {
        NativeSettingsGroup(title: "Output") {
            NativeSettingRow(title: "Paste Method", description: "Direct types using macOS input. None saves your transcription without inserting it.", descriptionAsHelp: true) {
                NativeChoice(title: "Paste method", selection: $model.method, options: NativeOutputSettings.Method.allCases.map { ($0, $0.label) })
            }
            NativeDivider()
            NativeSettingRow(title: "Clipboard Handling", description: "Restore your previous clipboard, or keep the transcription available to paste again.", descriptionAsHelp: true) {
                NativeChoice(title: "Clipboard handling", selection: $model.keepClipboard,
                    options: [(false, "Restore previous clipboard"), (true, "Keep dictation on clipboard")])
            }
            NativeDivider()
            NativeSettingRow(title: "Auto Submit", description: "Automatically presses the selected key after pasting. Leave off to review your text before sending.", descriptionAsHelp: true) {
                NativeChoice(title: "Submit after pasting", selection: $model.autoSubmit, options: NativeOutputSettings.Submit.allCases.map { ($0, $0.label) }).disabled(model.method == .none)
            }
        }
    }
}

struct NativeTrailingSpaceSetting: View {
    @ObservedObject private var model = NativeOutputSettings.shared
    var body: some View {
        NativeSettingRow(title: "Add a Trailing Space", description: "Append a space after the transcription unless it already ends in whitespace.", descriptionAsHelp: true) {
            Toggle("Add a trailing space", isOn: $model.trailingSpace).labelsHidden().toggleStyle(NativeToggleStyle(showsLabel: false)).fixedSize()
        }
    }
}
