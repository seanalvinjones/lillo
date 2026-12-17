import Foundation
import Combine
import LilloCore

enum NativeEngines {
    enum Model: String, CaseIterable, Identifiable, Sendable {
        case redux, v3, v2, sensevoice
        static let approved: [Self] = [.redux, .v3, .v2]
        var id: Self { self }
        var label: String {
            switch self { case .redux: "Parakeet Redux"; case .v3: "Parakeet V3"; case .v2: "Parakeet V2"; case .sensevoice: "SenseVoice" }
        }
        var directory: String {
            switch self { case .redux: "parakeet-redux"; case .v3: "parakeet-tdt-0.6b-v3"; case .v2: "parakeet-tdt-0.6b-v2"; case .sensevoice: "sensevoice-small" }
        }
        var description: String {
            switch self {
            case .redux: "Very fast, compact Core ML model for Apple Silicon."
            case .v3: "Fast and accurate"
            case .v2: "English-only speech recognition."
            case .sensevoice: "Chinese, English, Japanese, Korean and Cantonese."
            }
        }
        // Original catalog ratings, not measurements of the native backend.
        var accuracy: Double { switch self { case .redux: 0.78; case .v3: 0.80; case .v2: 0.85; case .sensevoice: 0.65 } }
        var speed: Double { switch self { case .redux: 0.98; case .v3: 0.85; case .v2: 0.85; case .sensevoice: 0.95 } }
        var languages: [String] {
            if self == .v2 { return ["en"] }
            if self == .sensevoice { return ["zh", "zh-Hans", "zh-Hant", "en", "yue", "ja", "ko"] }
            return ["bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "ru", "uk"]
        }
        func supports(language: String) -> Bool { language == "all" || languages.contains(language) }

    }
    static let helper = Bundle.main.url(forAuxiliaryExecutable: "lillo-asr")
        ?? ProcessInfo.processInfo.environment["LILLO_ASR_HELPER"].map { URL(fileURLWithPath: $0) }
        ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/lillo-redux")
    static let initialModel: Model = {
        if let value = UserDefaults.standard.string(forKey: "nativeTranscriptionModel"),
           let model = Model(rawValue: value), Model.approved.contains(model) { return model }
        if let data = try? Data(contentsOf: LibraryStore.productionDirectory.appendingPathComponent("settings_store.json")),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let settings = object["settings"] as? [String: Any] ?? object
            if settings["selected_model"] as? String == "parakeet-tdt-0.6b-v2" { return .v2 }
            if (settings["selected_model"] as? String)?.contains("v3") == true { return .v3 }
        }
        return .redux
    }()
    static func backend(_ model: Model) -> ReduxTranscriber {
        let language = NativeRecognitionLanguagePreference.shared
        return ReduxTranscriber(executable: helper, models: LibraryStore.productionDirectory.appendingPathComponent("models/" + model.directory), variant: model.rawValue, idleTimeout: ModelIdlePolicy.load().duration, languageProvider: { language.value })
    }
    static let recognition = RecognitionQueue(backend: backend(initialModel))
}

@MainActor
struct NativeModelRuntime {
    var initial: NativeEngines.Model
    var defaults: UserDefaults
    var unavailableReason: () -> String?
    var supportsAdditionalModels: () -> Bool
    var replace: (NativeEngines.Model) async throws -> Void
    var warm: () async throws -> Void
    var cachedModels: () -> Set<NativeEngines.Model> = { [] }
    var removeCachedModel: (NativeEngines.Model) throws -> Void = { _ in throw CocoaError(.featureUnsupported) }

    var warmWithProgress: ((@escaping @Sendable (ModelPreparationProgress) async -> Void) async throws -> Void)? = nil

    static func live() -> Self {
        Self(initial: NativeEngines.initialModel, defaults: .standard,
            unavailableReason: {
                if NativeVocabularyCapture.shared.isBusy { return "Finish the vocabulary recording before switching models." }
                let meetings = NativeMeetingModel.shared
                guard NativeHistoryRetry.shared.activeID == nil, NativeRecordingModel.shared.phase == .idle,
                      !NativeRecordingModel.shared.isStarting,
                      meetings.activeID == nil, meetings.processingID == nil,
                      !meetings.starting, !meetings.stopping, meetings.pendingIDs.isEmpty else {
                    return "Finish recording and transcription before switching models."
                }
                return nil
            }, supportsAdditionalModels: { NativeEngines.helper.lastPathComponent == "lillo-asr" },
            replace: { model in
                NativeMeetingModel.shared.cancelSpeakerAnalysis()
                let directory = LibraryStore.productionDirectory.appendingPathComponent("models/" + model.directory)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try await NativeEngines.recognition.replaceBackend(NativeEngines.backend(model))
            }, warm: { try await NativeEngines.recognition.warmUp(timeout: .seconds(600)) },
            cachedModels: {
                Set(NativeEngines.Model.approved.filter {
                    NativeModelCache.isPresent(at: LibraryStore.productionDirectory.appendingPathComponent("models/" + $0.directory), model: $0)
                })
            }, removeCachedModel: { model in
                try NativeModelRemoval.remove(model, root: LibraryStore.productionDirectory.appendingPathComponent("models")) {
                    _ = try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
                }
            }, warmWithProgress: { progress in
                try await NativeEngines.recognition.warmUp(timeout: .seconds(600), progress: progress)
            })
    }
}

@MainActor
final class NativeModelSettings: ObservableObject {
    static let shared = NativeModelSettings()
    @Published private(set) var selected: NativeEngines.Model
    @Published private(set) var preparing: NativeEngines.Model?
    @Published private(set) var engineAvailable = true
    @Published private(set) var downloaded: Set<NativeEngines.Model> = []
    @Published private(set) var progress: ModelPreparationProgress?
    @Published var error: String?
    private var preparation: Task<Void, Never>?
    private let runtime: NativeModelRuntime
    private var shuttingDown = false
    init(runtime: NativeModelRuntime = .live()) {
        self.runtime = runtime
        selected = runtime.initial
        downloaded = runtime.cachedModels()
    }
    func select(_ model: NativeEngines.Model) async {
        guard preparing == nil, !shuttingDown else { return }
        if let reason = runtime.unavailableReason() { error = reason; return }
        guard model == .redux || runtime.supportsAdditionalModels() else {
            error = "The native multi-model helper must be bundled before this model can be enabled."; return
        }
        preparing = model; error = nil; progress = nil
        let task = Task { await prepare(model) }
        preparation = task
        await task.value
        preparation = nil
        preparing = nil
        progress = nil
    }
    func removeDownload(_ model: NativeEngines.Model) {
        guard preparing == nil, !shuttingDown else { return }
        guard model != selected else { error = "Select another model before removing this download."; return }
        if let reason = runtime.unavailableReason() { error = reason; return }
        do {
            try runtime.removeCachedModel(model)
            error = nil
        } catch { self.error = "Could not remove the model download. " + error.localizedDescription }
        refreshDownloads()
    }
    func refreshDownloads() { downloaded = runtime.cachedModels() }
    func cancelPreparation() { preparation?.cancel() }
    func shutdown() async { shuttingDown = true; preparation?.cancel(); await preparation?.value }
    private func receiveProgress(_ update: ModelPreparationProgress) {
        guard preparing != nil, !shuttingDown, preparation?.isCancelled != true, update.isValid else { return }
        progress = update
    }
    private func prepare(_ model: NativeEngines.Model) async {
        defer { refreshDownloads() }
        var replaced = false
        do {
            try Task.checkCancellation()
            try await runtime.replace(model)
            replaced = true
            // Download/first Core ML compilation is setup, not a dictation
            // deadline. Allow explicit cancellation while setup completes.
            if let warm = runtime.warmWithProgress {
                try await warm { [weak self] update in
                    await self?.receiveProgress(update)
                }
            } else { try await runtime.warm() }
            try Task.checkCancellation()
            selected = model
            engineAvailable = true
            runtime.defaults.set(model.rawValue, forKey: "nativeTranscriptionModel")
        } catch {
            if replaced {
                do { try await runtime.replace(selected); engineAvailable = true }
                catch {
                    engineAvailable = false
                    self.error = "Model preparation failed and the previous engine could not be restored. Select a model again before recording. \(error.localizedDescription)"
                    return
                }
            }
            self.error = error is CancellationError ? "Model preparation cancelled. Your previous selection is retained." : "Model change did not finish. Your previous selection is retained. \(error.localizedDescription)"
        }
    }
}

/// Cache presence is a presentation hint. The inference helper still validates the model when loading.
enum NativeModelCache {
    static func isPresent(at directory: URL, model: NativeEngines.Model = .redux) -> Bool {
        let files = FileManager.default
        let modelFiles = model == .sensevoice
            ? ["SenseVoiceSmall_int8.mlmodelc", "SenseVoicePreprocessor.mlmodelc"]
            : ["Encoder.mlmodelc", "Decoder.mlmodelc", model == .v2 ? "JointDecision.mlmodelc" : "JointDecisionv3.mlmodelc", "Preprocessor.mlmodelc"]
        for name in modelFiles {
            guard let entries = try? files.contentsOfDirectory(at: directory.appendingPathComponent(name), includingPropertiesForKeys: nil), !entries.isEmpty else { return false }
        }
        let vocabularies = model == .sensevoice ? ["vocab.json"] : ["parakeet_vocab.json", "parakeet_v3_vocab.json"]
        return vocabularies.contains {
            let url = directory.appendingPathComponent($0)
            guard let data = try? Data(contentsOf: url), !data.isEmpty,
                  (try? JSONSerialization.jsonObject(with: data)) != nil else { return false }
            return true
        }
    }
}
