import Foundation
import Testing
import LilloCore
@testable import LilloNative

@MainActor
private final class ModelSettingsHarness {
    let suite = "lillo-model-test-" + UUID().uuidString
    var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    var busy: String?
    var v3Supported = true
    var switched: [NativeEngines.Model] = []
    var warmFailure = false
    var rollbackFailure = false
    var replaceFailure = false
    var holdWarm = false
    var cached: Set<NativeEngines.Model> = [.redux, .v3]
    var removed: [NativeEngines.Model] = []
    var removalFails = false
    var pending: CheckedContinuation<Void, Never>?

    func runtime() -> NativeModelRuntime {
        NativeModelRuntime(initial: .redux, defaults: defaults,
            unavailableReason: { self.busy }, supportsAdditionalModels: { self.v3Supported },
            replace: { model in
                self.switched.append(model)
                if self.replaceFailure { throw CocoaError(.fileReadUnknown) }
                if self.rollbackFailure && model == .redux { throw CocoaError(.fileReadUnknown) }
            }, warm: {
                if self.holdWarm { await withCheckedContinuation { self.pending = $0 } }
                if self.warmFailure { throw CocoaError(.fileReadUnknown) }
            }, cachedModels: { self.cached }, removeCachedModel: { model in
                if self.removalFails { throw CocoaError(.fileWriteNoPermission) }
                self.removed.append(model); self.cached.remove(model)
            })
    }
    func release() { pending?.resume(); pending = nil }
    func clean() { release(); defaults.removePersistentDomain(forName: suite) }
}

@MainActor
struct ModelSettingsTests {
    @Test func onlyApprovedParakeetModelsAreExposed() {
        #expect(NativeEngines.Model.approved == [.redux, .v3, .v2])
        #expect(!NativeEngines.Model.approved.contains(.sensevoice))
    }
    @Test func v2EnglishFilterAndCacheRejectV3Joint() throws {
        #expect(NativeEngines.Model.v2.languages == ["en"])
        #expect(NativeEngines.Model.v2.supports(language: "en"))
        #expect(!NativeEngines.Model.v2.supports(language: "fr"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("models/" + NativeEngines.Model.v2.directory)
        for name in ["Encoder", "Decoder", "Preprocessor", "JointDecision"] {
            let directory = cache.appendingPathComponent(name + ".mlmodelc")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data([1]).write(to: directory.appendingPathComponent("coremldata.bin"))
        }
        try Data("{}".utf8).write(to: cache.appendingPathComponent("parakeet_vocab.json"))
        #expect(NativeModelCache.isPresent(at: cache, model: .v2))
        #expect(!NativeModelCache.isPresent(at: cache, model: .v3))
        let settings = root.appendingPathComponent("settings_store.json")
        let legacy = Data(#"{"settings":{"selected_model":"parakeet-tdt-0.6b-v2"}}"#.utf8)
        try legacy.write(to: settings)
        #expect(NativeSetupModel.hasSavedModelSelection(directory: root))
        #expect(try Data(contentsOf: settings) == legacy)
    }

    @Test func senseVoiceLanguageAndCacheInventoryUseItsOwnFiles() throws {
        #expect(NativeModelCatalog.languageLabel("zh-Hans", locale: Locale(identifier: "en")).contains("Simplified"))
        #expect(NativeModelCatalog.languageLabel("zh-Hant", locale: Locale(identifier: "en")).contains("Traditional"))
        #expect(NativeEngines.Model.sensevoice.supports(language: "ja"))
        #expect(NativeEngines.Model.sensevoice.supports(language: "en"))
        #expect(!NativeEngines.Model.sensevoice.supports(language: "fr"))
        #expect(!NativeEngines.Model.v3.supports(language: "ja"))
        #expect(NativeEngines.Model.allCases.allSatisfy { $0.supports(language: "all") })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent(NativeEngines.Model.sensevoice.directory)
        #expect(cache.lastPathComponent == "sensevoice-small")
        for name in ["SenseVoiceSmall_int8.mlmodelc", "SenseVoicePreprocessor.mlmodelc"] {
            let directory = cache.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data([1]).write(to: directory.appendingPathComponent("coremldata.bin"))
        }
        #expect(!NativeModelCache.isPresent(at: cache, model: .sensevoice))
        try Data("{\"0\":\"word\"}".utf8).write(to: cache.appendingPathComponent("vocab.json"))
        #expect(NativeModelCache.isPresent(at: cache, model: .sensevoice))
        #expect(!NativeModelCache.isPresent(at: cache, model: .redux))
        #expect(!NativeModelCache.isPresent(at: cache.appendingPathComponent("sensevoice-small"), model: .sensevoice))
        var offered: URL?
        try NativeModelRemoval.remove(.sensevoice, root: root) { offered = $0 }
        #expect(offered?.standardizedFileURL.path == cache.standardizedFileURL.path)
    }
    @Test func senseVoiceFailureAndCancellationRetainReduxTwentyTimes() async throws {
        for iteration in 0..<20 {
            let harness = ModelSettingsHarness(); defer { harness.clean() }
            let model = NativeModelSettings(runtime: harness.runtime())
            if iteration.isMultiple(of: 2) {
                harness.warmFailure = true
                await model.select(.sensevoice)
            } else {
                harness.holdWarm = true
                let selection = Task { await model.select(.sensevoice) }
                for _ in 0..<100 {
                    if harness.pending != nil { break }
                    try await Task.sleep(for: .milliseconds(5))
                }
                #expect(harness.pending != nil)
                model.cancelPreparation(); harness.release(); await selection.value
            }
            #expect(model.selected == .redux && model.preparing == nil && model.engineAvailable)
            #expect(harness.switched == [.sensevoice, .redux])
            #expect(harness.defaults.object(forKey: "nativeTranscriptionModel") == nil)
            #expect(model.error != nil)
        }
    }
    @Test func v3InventoryAndRemovalUseTheHelpersActualCacheFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let actual = root.appendingPathComponent("parakeet-tdt-0.6b-v3")
        let oldAlias = root.appendingPathComponent("parakeet-v3-coreml")
        try FileManager.default.createDirectory(at: oldAlias, withIntermediateDirectories: true)
        for name in ["Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc", "Preprocessor.mlmodelc"] {
            let directory = actual.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data([1]).write(to: directory.appendingPathComponent("coremldata.bin"))
        }
        try Data("{}".utf8).write(to: actual.appendingPathComponent("parakeet_vocab.json"))
        let selectedPath = root.appendingPathComponent(NativeEngines.Model.v3.directory)
        #expect(NativeModelCache.isPresent(at: selectedPath))
        #expect(!NativeModelCache.isPresent(at: oldAlias))
        var recycled: URL?
        try NativeModelRemoval.remove(.v3, root: root) { recycled = $0 }
        #expect(recycled?.standardizedFileURL.path == actual.standardizedFileURL.path)
        #expect(recycled?.standardizedFileURL.path != oldAlias.standardizedFileURL.path)
        #expect(FileManager.default.fileExists(atPath: oldAlias.path))
    }

    @Test func progressCancellationRestoresSelectionAcrossTwentyAttempts() async throws {
        let harness = ModelSettingsHarness(); defer { harness.clean() }
        let update = try JSONDecoder().decode(ModelPreparationProgress.self, from: Data(#"{"phase":"downloading","completed":2,"total":5}"#.utf8))
        var runtime = harness.runtime()
        runtime.warmWithProgress = { callback in
            await callback(update)
            try await Task.sleep(for: .seconds(5))
        }
        let model = NativeModelSettings(runtime: runtime)
        for _ in 0..<20 {
            let task = Task { await model.select(.v3) }
            for _ in 0..<1000 {
                if model.progress != nil { break }
                await Task.yield()
            }
            #expect(model.progress == update && model.preparing == .v3)
            model.cancelPreparation()
            await task.value
            #expect(model.progress == nil && model.preparing == nil)
            #expect(model.selected == .redux && model.engineAvailable)
        }
        #expect(harness.switched.count == 40)
    }

    @Test func removalProtectsSelectedBusyAndFailedDownloadsAcrossTwentyCycles() {
        let harness = ModelSettingsHarness(); defer { harness.clean() }
        let model = NativeModelSettings(runtime: harness.runtime())
        model.removeDownload(.redux)
        #expect(harness.removed.isEmpty && model.selected == .redux)
        harness.busy = "Recording"
        model.removeDownload(.v3)
        #expect(harness.removed.isEmpty && model.error == "Recording")
        harness.busy = nil; harness.removalFails = true
        model.removeDownload(.v3)
        #expect(harness.removed.isEmpty && model.downloaded.contains(.v3) && model.error != nil)
        harness.removalFails = false
        for _ in 0..<20 {
            harness.cached.insert(.v3); model.refreshDownloads()
            model.removeDownload(.v3)
            #expect(model.downloaded == [.redux] && model.error == nil && model.engineAvailable)
            #expect(model.selected == .redux)
        }
        #expect(harness.removed == Array(repeating: .v3, count: 20))
        #expect(harness.switched.isEmpty)
    }

    @Test func removalOnlyOffersExactDirectoryAndRejectsSymlink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent(NativeEngines.Model.v3.directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var offered: [URL] = []
        try NativeModelRemoval.remove(.v3, root: root) { offered.append($0) }
        #expect(offered == [folder.standardizedFileURL])
        #expect(FileManager.default.fileExists(atPath: folder.path))
        let link = root.appendingPathComponent(NativeEngines.Model.redux.directory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        #expect(throws: Error.self) { try NativeModelRemoval.remove(.redux, root: root) { offered.append($0) } }
        #expect(offered.count == 1)
    }

    @Test func downloadInventoryRejectsEmptyAndPartialCachesAcrossTwentyChecks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #expect(!NativeModelCache.isPresent(at: root))
        for name in ["Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc", "Preprocessor.mlmodelc"] {
            let folder = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            #expect(!NativeModelCache.isPresent(at: root))
            try Data([1]).write(to: folder.appendingPathComponent("fixture"))
        }
        let vocab = root.appendingPathComponent("parakeet_vocab.json")
        try Data("broken".utf8).write(to: vocab)
        #expect(!NativeModelCache.isPresent(at: root))
        try Data("{\"0\":\"word\"}".utf8).write(to: vocab)
        for _ in 0..<20 { #expect(NativeModelCache.isPresent(at: root)) }
        #expect(try Data(contentsOf: vocab) == Data("{\"0\":\"word\"}".utf8))
    }

    @Test func rejectedReplacementDoesNotReplaceHealthyEngineAgain() async {
        let harness = ModelSettingsHarness(); defer { harness.clean() }
        let model = NativeModelSettings(runtime: harness.runtime())
        harness.replaceFailure = true
        await model.select(.v3)
        #expect(harness.switched == [.v3])
        #expect(model.selected == .redux && model.engineAvailable)
        #expect(harness.defaults.object(forKey: "nativeTranscriptionModel") == nil)
    }
    @Test func twentySwitchesPersistOnlyPreparedSelection() async throws {
        let harness = ModelSettingsHarness(); defer { harness.clean() }
        let model = NativeModelSettings(runtime: harness.runtime())
        for i in 0..<20 {
            let choice = NativeEngines.Model.allCases[i % NativeEngines.Model.allCases.count]
            await model.select(choice)
            #expect(model.selected == choice)
            #expect(harness.defaults.string(forKey: "nativeTranscriptionModel") == choice.rawValue)
            #expect(model.preparing == nil && model.engineAvailable && model.error == nil)
        }
        #expect(harness.switched.count == 20)
    }

    @Test func busyAndUnsupportedRequestsDoNotTouchEngineOrPreferences() async {
        let harness = ModelSettingsHarness(); defer { harness.clean() }
        let model = NativeModelSettings(runtime: harness.runtime())
        harness.busy = "Meeting is stopping"
        await model.select(.v3)
        #expect(model.error == "Meeting is stopping")
        harness.busy = nil; harness.v3Supported = false
        await model.select(.v3)
        #expect(model.error?.contains("multi-model helper") == true)
        #expect(harness.switched.isEmpty)
        #expect(harness.defaults.object(forKey: "nativeTranscriptionModel") == nil)
    }

    @Test func failureRestoresPreviousEngineAndAllowsRetry() async {
        let harness = ModelSettingsHarness(); defer { harness.clean() }
        let model = NativeModelSettings(runtime: harness.runtime())
        harness.warmFailure = true
        await model.select(.v3)
        #expect(harness.switched == [.v3, .redux])
        #expect(model.selected == .redux && model.engineAvailable)
        #expect(harness.defaults.object(forKey: "nativeTranscriptionModel") == nil)
        harness.warmFailure = false
        await model.select(.v3)
        #expect(model.selected == .v3 && model.error == nil)
    }

    @Test func failedRollbackBlocksRecordingUntilSuccessfulPreparation() async {
        let harness = ModelSettingsHarness(); defer { harness.clean() }
        let model = NativeModelSettings(runtime: harness.runtime())
        harness.warmFailure = true; harness.rollbackFailure = true
        await model.select(.v3)
        #expect(!model.engineAvailable)
        #expect(model.error?.contains("could not be restored") == true)
        harness.warmFailure = false; harness.rollbackFailure = false
        await model.select(.redux)
        #expect(model.engineAvailable && model.error == nil)
    }

    @Test func cancelRejectsLateWarmResultAndConcurrentSwitch() async throws {
        let harness = ModelSettingsHarness(); defer { harness.clean() }
        let model = NativeModelSettings(runtime: harness.runtime())
        harness.holdWarm = true
        let selection = Task { await model.select(.v3) }
        for _ in 0..<100 {
            if harness.pending != nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(harness.pending != nil)
        await model.select(.redux)
        #expect(harness.switched == [.v3])
        model.cancelPreparation()
        harness.release()
        await selection.value
        #expect(model.selected == .redux && model.preparing == nil)
        #expect(harness.switched == [.v3, .redux])
        #expect(harness.defaults.object(forKey: "nativeTranscriptionModel") == nil)
        #expect(model.error?.contains("cancelled") == true)
        await model.shutdown()
        await model.select(.v3)
        #expect(harness.switched == [.v3, .redux])
    }
}
