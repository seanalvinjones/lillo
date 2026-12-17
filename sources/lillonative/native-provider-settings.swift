import SwiftUI
import LilloCore

@MainActor final class NativeProviderSettingsModel: ObservableObject {
    @Published var configuration = PolishingConfiguration()
    @Published var key = ""
    @Published private(set) var loaded = false
    @Published private(set) var saving = false
    @Published private(set) var refreshing = false
    @Published private(set) var models: [String] = []
    @Published var error: String?
    private let store: PolishingConfigurationStore
    private var saved = PolishingConfiguration()
    private var savedKey = ""
    private let readKey: (PolishingProvider) throws -> String?
    private let writeKey: (String, PolishingProvider) throws -> Void
    init(directory: URL = LibraryStore.productionDirectory,
         readKey: @escaping (PolishingProvider) throws -> String? = PolishingCredentials.read,
         writeKey: @escaping (String, PolishingProvider) throws -> Void = { try PolishingCredentials.write($0, provider: $1) }) {
        store = PolishingConfigurationStore(directory: directory); self.readKey = readKey; self.writeKey = writeKey
    }
    private func credential(_ provider: PolishingProvider) async throws -> String {
        if provider == .local || provider == .apple { return "" }
        if let value = try readKey(provider) { return value }
        return try await store.legacyKey(for: provider)
    }
    func load() async {
        guard !saving else { return }
        saving = true; defer { saving = false }
        do {
            let value = try await store.load(), key = try await credential(value.provider)
            configuration = value; saved = value; self.key = key; savedKey = key; loaded = true; error = nil
        } catch { self.error = error.localizedDescription }
    }
    @discardableResult func save() async -> Bool {
        guard loaded, !saving else { return false }
        saving = true; defer { saving = false }
        let value = configuration, key = key
        do {
            if key != savedKey { try writeKey(key, value.provider); savedKey = key }
            if value != saved { try await store.save(value, expected: saved); saved = value }
            error = nil; return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func select(_ provider: PolishingProvider) async {
        while saving { do { try await Task.sleep(for: .milliseconds(10)) } catch { return } }
        guard await save() else { return }
        saving = true; defer { saving = false }
        do {
            var value = configuration; value.provider = provider
            let key = try await credential(provider)
            try await store.save(value, expected: saved)
            configuration = value; saved = value; self.key = key; savedKey = key; models = []; error = nil
        } catch { self.error = error.localizedDescription }
    }
    func refreshModels() async {
        while saving { do { try await Task.sleep(for: .milliseconds(10)) } catch { return } }
        guard !refreshing, await save() else { return }
        let value = configuration, key = key
        refreshing = true; defer { refreshing = false }
        do {
            let choices = try await ProviderPolisher(configuration: value, key: key).models()
            guard configuration == value, self.key == key else { return }
            models = choices; error = nil
        } catch { if configuration == value, self.key == key { self.error = error.localizedDescription } }
    }
}

struct NativeProviderSettings: View {
    @StateObject private var model: NativeProviderSettingsModel
    init(directory: URL) { _model = StateObject(wrappedValue: NativeProviderSettingsModel(directory: directory)) }
    @FocusState private var focused: Field?
    @State private var modelsExpanded = false
    @State private var modelQuery = ""
    @Environment(\.colorScheme) private var scheme
    private enum Field: Hashable { case key, url, model }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = model.error {
                Text(error).font(NativeTypography.caption).foregroundStyle(.orange).padding(16)
                Button("Reload provider settings") { Task { await model.load() } }.padding(.horizontal, 16)
            }
            if model.loaded {
                NativeSettingRow(title: "Provider") {
                    NativeChoice(title: "Polishing provider", selection: Binding(get: { model.configuration.provider }, set: { provider in
                        focused = nil
                        Task { await model.select(provider) }
                    }), options: PolishingProvider.allCases.map { ($0, $0.label) })
                }
                if model.configuration.provider != .apple {
                    if model.configuration.provider == .custom {
                        NativeDivider()
                        NativeSettingRow(title: "Base URL") {
                            TextField("https://provider.example/v1", text: $model.configuration.customURL)
                                .textFieldStyle(.plain).focused($focused, equals: .url)
                                .frame(maxWidth: 250).accessibilityLabel("Provider base URL")
                                .onSubmit { Task { await model.save() } }
                        }
                    }
                    if model.configuration.provider != .local {
                        NativeDivider()
                        NativeSettingRow(title: "API key") {
                            SecureField("API key", text: $model.key).textFieldStyle(.plain)
                                .focused($focused, equals: .key).frame(maxWidth: 250).accessibilityLabel("Provider API key")
                                .onSubmit { Task { await model.save() } }
                        }
                    }
                    NativeDivider()
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Model").font(NativeTypography.body(14, weight: .medium))
                        HStack(spacing: 8) {
                            HStack(spacing: 8) {
                                TextField("Enter a model ID", text: Binding(get: { model.configuration.model }, set: { model.configuration.model = $0 }))
                                    .textFieldStyle(.plain).focused($focused, equals: .model).accessibilityLabel("Polishing model")
                                    .onSubmit { Task { await model.save() } }
                                if !model.models.isEmpty {
                                    Button { modelQuery = ""; modelsExpanded.toggle() } label: {
                                        Image(systemName: "chevron.down").font(.system(size: 10)).frame(width: 24, height: 30)
                                    }.buttonStyle(NativePlainButtonStyle()).accessibilityLabel("Choose polishing model")
                                        .popover(isPresented: $modelsExpanded) {
                                            VStack(spacing: 8) {
                                                TextField("Search models", text: $modelQuery).textFieldStyle(.plain).padding(10)
                                                NativeDivider()
                                                ScrollView {
                                                    VStack(spacing: 2) {
                                                        ForEach(model.models.filter { modelQuery.isEmpty || $0.localizedCaseInsensitiveContains(modelQuery) }, id: \.self) { name in
                                                            Button {
                                                                model.configuration.model = name; modelsExpanded = false
                                                                Task { await model.save() }
                                                            } label: {
                                                                HStack {
                                                                    Text(name).lineLimit(2)
                                                                    Spacer()
                                                                    if name == model.configuration.model { Image(systemName: "checkmark") }
                                                                }.padding(10).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                                            }.buttonStyle(NativeChoiceRowStyle())
                                                        }
                                                    }
                                                }.scrollIndicators(.hidden).frame(maxHeight: 240)
                                            }.font(NativeTypography.body(13)).padding(8).frame(width: 280)
                                                .background(NativePalette.background(scheme))
                                        }
                                }
                            }.padding(.horizontal, 13).frame(height: 38)
                                .overlay { RoundedRectangle(cornerRadius: 19, style: .circular).strokeBorder(NativePalette.line(scheme), lineWidth: 1) }
                            Button { focused = nil; Task { await model.refreshModels() } } label: {
                                Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
                            }.buttonStyle(NativePlainButtonStyle()).accessibilityLabel("Refresh polishing models").help("Refresh models")
                                .disabled(model.refreshing)
                        }
                        NativeDivider()
                        if model.refreshing { Text("Loading models…").font(NativeTypography.caption).foregroundStyle(.lilloSecondary) }
                    }.padding(16)
                }
                Text(model.configuration.provider == .local ? "Polishing stays on this Mac." : (model.configuration.provider == .apple ? "Uses Apple Intelligence on this Mac when available. If unavailable, your original words are kept." : "Polishing sends your dictation to the selected provider. New API keys are stored in macOS Keychain."))
                    .font(NativeTypography.caption).foregroundStyle(.lilloSecondary).padding(16)
            }
        }.disabled(model.saving)
            .task { await model.load() }
            .onChange(of: focused) { old, new in if old != nil && old != new { Task { await model.save() } } }
            .onDisappear { Task { await model.save() } }
    }
}

@MainActor enum NativeConfiguredPolishing {
    static func polish(_ text: String, style: WritingStyle, preferences: WritingPreferences) async throws -> String {
        try await LocalPolisher(generate: { input in
            let store = PolishingConfigurationStore()
            let configuration = try await store.load()
            let key: String
            if configuration.provider == .local || configuration.provider == .apple { key = "" }
            else if let stored = try await Task.detached(priority: .userInitiated, operation: { try PolishingCredentials.read(configuration.provider) }).value { key = stored }
            else { key = try await store.legacyKey(for: configuration.provider) }
            try Task.checkCancellation()
            return try await ProviderPolisher(configuration: configuration, key: key)
                .generate(input, style: style, instructions: preferences.selectedPolishingPrompt?.prompt)
        }).polish(text).text
    }
    static func warm() async throws {
        let configuration = try await PolishingConfigurationStore().load()
        if configuration.provider == .local, !configuration.model.isEmpty {
            let preferences = try await WritingPreferencesStore().load()
            try await LocalPolisher.warmUp(model: configuration.model,
                instructions: preferences.selectedPolishingPrompt?.prompt ?? PolishingPrompt.standard.prompt)
        }
    }
}
