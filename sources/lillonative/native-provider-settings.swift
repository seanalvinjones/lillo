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
    @State private var enteringModel = false
    @State private var customModel = ""
    private let customOption = "__lillo_enter_model__"
    private var modelOptions: [(String, String)] {
        let names = Set(model.models + [model.configuration.model]).filter { !$0.isEmpty }.sorted()
        return names.map { ($0, $0) } + [(customOption, "Enter model ID…")]
    }
    private func applyModel() {
        let value = customModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        model.configuration.model = value
        enteringModel = false
        Task { await model.save() }
    }
    @Environment(\.colorScheme) private var scheme
    private enum Field: Hashable { case key, url }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = model.error {
                NativeNotice(error).padding(NativeCardLayout.insets)
                Button("Reload provider settings") { Task { await model.load() } }.padding(.horizontal, NativeCardLayout.horizontal)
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
                    NativeSettingRow(title: "Model") {
                        HStack(spacing: 8) {
                            NativeChoice(title: "Polishing model", selection: Binding(get: {
                                model.configuration.model
                            }, set: { name in
                                if name == customOption {
                                    customModel = model.configuration.model
                                    enteringModel = true
                                } else {
                                    model.configuration.model = name
                                    Task { await model.save() }
                                }
                            }), options: modelOptions, fixedWidth: 190)
                            .popover(isPresented: $enteringModel, arrowEdge: .bottom) {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("Model ID").font(NativeTypography.body())
                                    TextField("Model ID from your provider", text: $customModel).onSubmit { applyModel() }
                                    Button("Save", action: applyModel).buttonStyle(NativeControlButtonStyle(primary: true))
                                }.padding(16).modifier(NativeMenuSurface())
                            }
                            if model.refreshing { ProgressView().controlSize(.small) }
                            else {
                                Button { focused = nil; Task { await model.refreshModels() } } label: {
                                    Image(systemName: "arrow.clockwise").frame(width: 22, height: 24)
                                }.buttonStyle(NativePlainButtonStyle()).help("Refresh models").accessibilityLabel("Refresh models")
                            }
                        }
                    }
                }
                if model.configuration.provider != .local && model.configuration.provider != .apple {
                    Text("Polishing sends dictation to your provider. API keys stay in Keychain.")
                        .font(NativeTypography.caption).foregroundStyle(.lilloSecondary).padding(NativeCardLayout.insets)
                }
            }
        }.disabled(model.saving)
            .task { await model.load() }
            .task(id: model.loaded && model.configuration.provider == .local) {
                if model.loaded && model.configuration.provider == .local { await model.refreshModels() }
            }
            .onChange(of: focused) { old, new in if old != nil && old != new { Task { await model.save() } } }
            .onDisappear { Task { await model.save() } }
    }
}

@MainActor enum NativeConfiguredPolishing {
    static func polish(_ text: String, preferences: WritingPreferences) async throws -> String {
        try await LocalPolisher(generate: { input in
            let store = PolishingConfigurationStore()
            let configuration = try await store.load()
            let key: String
            if configuration.provider == .local || configuration.provider == .apple { key = "" }
            else if let stored = try await Task.detached(priority: .userInitiated, operation: { try PolishingCredentials.read(configuration.provider) }).value { key = stored }
            else { key = try await store.legacyKey(for: configuration.provider) }
            try Task.checkCancellation()
            return try await ProviderPolisher(configuration: configuration, key: key)
                .generate(input, instructions: preferences.selectedPolishingPrompt?.prompt)
        }).polish(text).text
    }
    /// Cleanup during speech is limited to the on-device model: a cloud provider
    /// must never receive words from a dictation the user may still cancel.
    static func progressive(_ preferences: WritingPreferences) async -> ProgressivePolisher? {
        let instructions = preferences.selectedPolishingPrompt?.prompt
        guard preferences.polishingEnabled, ProgressivePolisher.supports(instructions),
              let configuration = try? await PolishingConfigurationStore().load(),
              configuration.provider == .local, !configuration.model.isEmpty else { return nil }
        let polisher = ProviderPolisher(configuration: configuration, key: "")
        return ProgressivePolisher(prepare: { preferences.prepare($0).text },
                                   generate: { try await polisher.generate($0, instructions: instructions) })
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
