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
    @Environment(\.colorScheme) private var scheme
    @State private var apps: [(String, String)] = []
    private let appChoices: @MainActor () -> [(String, String)]
    @State private var trigger = ""
    @State private var expansion = ""
    @State private var appID = ""
    @State private var style: WritingStyle = .concise
    init(model: NativeWritingSettingsModel = NativeWritingSettingsModel(), expanded: Bool = false, vocabularyOnly: Bool = false, appChoices: @escaping @MainActor () -> [(String, String)] = NativeWritingSettingsView.runningApps) {
        self.vocabularyOnly = vocabularyOnly
        _model = StateObject(wrappedValue: model)
        self.appChoices = appChoices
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
                if !vocabularyOnly {
                writingCard("Spoken snippets", help: "Speak a shortcut on its own to insert its exact saved text, without an AI request.") {
                    HStack(alignment: .center, spacing: 12) {
                        underlineField("Spoken shortcut", placeholder: "e.g. my booking link", text: $trigger)
                        underlineField("Snippet text", placeholder: "Text to insert", text: $expansion)
                        Button { saveSnippet() } label: { Image(systemName: "plus").frame(width: 32, height: 32) }
                            .buttonStyle(NativePlainButtonStyle()).accessibilityLabel("Add or update snippet")
                            .disabled(WritingPreferences.normalizeTrigger(trigger).isEmpty || expansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    ForEach(model.preferences.snippets.keys.sorted(), id: \.self) { key in
                        NativeDivider()
                        HStack(spacing: 12) {
                            Button { trigger = key; expansion = model.preferences.snippets[key] ?? "" } label: {
                                HStack {
                                    Text(key).lineLimit(1)
                                    Spacer()
                                    Text(model.preferences.snippets[key] ?? "").foregroundStyle(.lilloSecondary).lineLimit(1)
                                }.contentShape(Rectangle())
                            }.buttonStyle(NativePlainButtonStyle()).help("Edit " + key)
                            Button { var value = model.preferences; value.snippets.removeValue(forKey: key); Task { await model.save(value) } }
                                label: { Image(systemName: "trash") }.buttonStyle(NativePlainButtonStyle()).accessibilityLabel("Remove snippet " + key)
                        }.font(NativeTypography.body(13)).padding(.vertical, 4)
                    }
                }
                writingCard("Writing style by app", help: "Choose an app and a writing style. Styles use the same polishing request; Verbatim skips polishing.") {
                    NativeAppStyleComposer(appID: $appID, style: $style, apps: apps, save: saveStyle)
                    ForEach(model.preferences.styles.keys.sorted(), id: \.self) { key in
                        NativeDivider()
                        HStack(spacing: 12) {
                            Text(apps.first { $0.0 == key }?.1 ?? key).lineLimit(1).help(key)
                            Spacer()
                            Text(model.preferences.styles[key]?.label ?? "Default").foregroundStyle(.lilloSecondary)
                            Button { var value = model.preferences; value.styles.removeValue(forKey: key); Task { await model.save(value) } }
                                label: { Image(systemName: "trash") }.buttonStyle(NativePlainButtonStyle()).accessibilityLabel("Remove style for " + key)
                        }.font(NativeTypography.body(13)).padding(.vertical, 4)
                    }
                }
                }
            }
        }.disabled(model.saving).task { await load() }
    }
    private func load() async { await model.load(); if !vocabularyOnly { apps = appChoices() } }
    @MainActor static func runningApps() -> [(String, String)] {
        var choices: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, !id.isEmpty else { continue }
            choices[id] = app.localizedName ?? id
        }
        return choices.map { ($0.key, $0.value) }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }
    private func writingCard<Content: View>(_ title: String, help: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(NativeTypography.body(14, weight: .medium))
            Text(help).font(NativeTypography.caption).foregroundStyle(.lilloSecondary).fixedSize(horizontal: false, vertical: true)
            content()
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(NativePalette.line(scheme), lineWidth: 1) }
    }
    private func underlineField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(spacing: 8) {
            TextField(placeholder, text: text).textFieldStyle(.plain).font(NativeTypography.body(13)).accessibilityLabel(label)
            NativeDivider()
        }.frame(maxWidth: .infinity)
    }
    private func saveSnippet() {
        var value = model.preferences
        value.snippets[WritingPreferences.normalizeTrigger(trigger)] = expansion
        Task { await model.save(value); if model.error == nil { trigger = ""; expansion = "" } }
    }
    private func saveStyle() {
        var value = model.preferences
        value.styles[appID] = style
        Task { await model.save(value); if model.error == nil { appID = "" } }
    }
}

/// Keep the app/style controls within the compact settings column.
struct NativeAppStyleComposer: View {
    @Binding var appID: String
    @Binding var style: WritingStyle
    let apps: [(String, String)]
    let save: () -> Void
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                appPicker
                stylePicker
                Spacer(minLength: 0)
                addButton
            }
            VStack(alignment: .leading, spacing: 12) {
                appPicker
                HStack(spacing: 12) {
                    stylePicker
                    Spacer(minLength: 0)
                    addButton
                }
            }
        }
    }
    private var appPicker: some View {
        NativeChoice(title: "Application", selection: $appID, options: [("", "Choose an app")] + apps, fixedWidth: 210)
    }
    private var stylePicker: some View {
        NativeChoice(title: "Writing style", selection: $style, options: WritingStyle.allCases.map { ($0, $0.label) }, fixedWidth: 150)
    }
    private var addButton: some View {
        Button(action: save) { Image(systemName: "plus").frame(width: 32, height: 32) }
            .buttonStyle(NativePlainButtonStyle()).accessibilityLabel("Add or update app style").disabled(appID.isEmpty)
    }
}
