import Foundation
import Testing
import SwiftUI
import AppKit
@testable import LilloNative

struct OnboardingTests {
    @MainActor @Test func modelPreparationAdvancesOnlyOnSuccessAcrossTwentyAttempts() async throws {
        for iteration in 0..<20 {
            let suite = "lillo-setup-prepare-" + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let setup = NativeSetupModel(defaults: defaults, returningUser: false, check: {
                NativePermissionSnapshot(microphone: true, accessibility: true, input: true, systemAudio: false)
            })
            let fails = iteration.isMultiple(of: 2)
            let models = NativeModelSettings(runtime: NativeModelRuntime(initial: .redux, defaults: defaults,
                unavailableReason: { nil }, supportsAdditionalModels: { true }, replace: { _ in },
                warm: { if fails { throw CocoaError(.fileReadUnknown) } }))
            await setup.prepareModel(.sensevoice, using: models)
            #expect(setup.step == (fails ? .model : .shortcut))
            #expect(setup.modelPrepared == !fails)
            #expect(!defaults.bool(forKey: "nativeSetupComplete"))
            #expect(models.selected == (fails ? .redux : .sensevoice))
        }
    }
    @MainActor @Test func failedSenseVoiceCacheDoesNotSkipSetup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try JSONSerialization.data(withJSONObject: ["selected_model": "sense-voice-int8"])
        try data.write(to: root.appendingPathComponent("settings_store.json"))
        #expect(!NativeSetupModel.hasSavedModelSelection(directory: root))
        let cache = root.appendingPathComponent("models/sensevoice-small")
        for name in ["SenseVoiceSmall_int8.mlmodelc", "SenseVoicePreprocessor.mlmodelc"] {
            let folder = cache.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([1]).write(to: folder.appendingPathComponent("fixture.bin"))
        }
        try Data("invalid".utf8).write(to: cache.appendingPathComponent("vocab.json"))
        #expect(!NativeSetupModel.hasSavedModelSelection(directory: root))
        try Data("{\"0\":\"word\"}".utf8).write(to: cache.appendingPathComponent("vocab.json"))
        #expect(NativeSetupModel.hasSavedModelSelection(directory: root))
        #expect(try Data(contentsOf: root.appendingPathComponent("settings_store.json")) == data)
    }
    @MainActor @Test func practiceInsertionOnlyTouchesTheDesignatedEditableCanvas() {
        let editor = NSTextView()
        editor.string = "Untouched"
        #expect(!NativePaste.insertPractice("ignored", responder: editor))
        #expect(editor.string == "Untouched")
        editor.identifier = NSUserInterfaceItemIdentifier("lillo-dictation-practice")
        for _ in 0..<20 {
            editor.string = "Before replace after"
            editor.setSelectedRange(NSRange(location: 7, length: 7))
            #expect(NativePaste.insertPractice("spoken words", responder: editor))
            #expect(editor.string == "Before spoken words after")
        }
        editor.isEditable = false
        #expect(!NativePaste.insertPractice("ignored", responder: editor))
        #expect(!NativePaste.insertPractice("ignored", responder: nil))
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"] != nil))
    func onboardingRendersAllStepsWithoutOpeningWindows() async throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for step in 0..<3 {
            let suite = "lillo-onboarding-render-" + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let model = NativeSetupModel(defaults: defaults, returningUser: false, check: {
                NativePermissionSnapshot(microphone: step != 0, accessibility: step != 0, input: step != 0, systemAudio: false)
            })
            if step == 2 { model.modelPrepared = true; model.advance() }
            let models = NativeModelSettings(runtime: NativeModelRuntime(initial: .redux, defaults: defaults,
                unavailableReason: { nil }, supportsAdditionalModels: { true },
                replace: { _ in Issue.record("Rendering must not select a model") },
                warm: { Issue.record("Rendering must not load a model") }))
            for dark in [false, true] {
                let view = NSHostingView(rootView: NativeOnboardingView(model: model, models: models, applicationURL: URL(fileURLWithPath: "/Applications/Lillo.app"))
                    .frame(width: 680, height: 570).background(dark ? Color(white: 0.065) : .white)
                    .environment(\.colorScheme, dark ? .dark : .light))
                view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                view.frame = NSRect(x: 0, y: 0, width: 680, height: 570)
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
                view.layoutSubtreeIfNeeded()
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let data = try #require(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: directory.appendingPathComponent("onboarding-\(step)-\(dark ? "dark" : "light").png"))
                #expect(data.count > 1000)
                #expect(view.window == nil)
            }
        }
    }

    @MainActor @Test func legacyModelChoiceAloneDoesNotSkipRequiredCoreMLSetup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try JSONSerialization.data(withJSONObject: ["settings": ["selected_model": "parakeet-tdt-0.6b-v3-int8"]])
        let settings = root.appendingPathComponent("settings_store.json")
        try data.write(to: settings)
        #expect(!NativeSetupModel.hasSavedModelSelection(directory: root))
        let cache = root.appendingPathComponent("models/parakeet-tdt-0.6b-v3")
        for name in ["Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc", "Preprocessor.mlmodelc"] {
            let directory = cache.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data([1]).write(to: directory.appendingPathComponent("fixture.bin"))
        }
        try Data("{}".utf8).write(to: cache.appendingPathComponent("parakeet_vocab.json"))
        #expect(NativeSetupModel.hasSavedModelSelection(directory: root))
        #expect(try Data(contentsOf: settings) == data)
    }

    @MainActor @Test func setupUsesActualPermissionAndModelResultsAndRemembersCompletion() throws {
        let suite = "lillo-setup-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let probe = PermissionProbe()
        let model = NativeSetupModel(defaults: defaults, returningUser: false, check: { probe.value })
        #expect(model.step == .permissions)
        model.advance()
        #expect(model.step == .permissions)
        probe.value = NativePermissionSnapshot(microphone: true, accessibility: true, input: true, systemAudio: false)
        model.refreshPermissions()
        model.advance()
        #expect(model.step == .model)
        model.advance()
        #expect(model.step == .model)
        model.modelPrepared = true
        model.advance()
        #expect(model.step == .shortcut)
        model.advance()
        #expect(model.step == .complete)
        let reopened = NativeSetupModel(defaults: defaults, returningUser: false, check: { probe.value })
        #expect(reopened.step == .complete)
    }

    @MainActor @Test func returningUsersSkipModelSetupAndDeferralDoesNotFalselyCompleteSetup() throws {
        let suite = "lillo-setup-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let permissions = NativePermissionSnapshot(microphone: true, accessibility: true, input: true, systemAudio: false)
        let model = NativeSetupModel(defaults: defaults, returningUser: true, check: { permissions })
        #expect(model.step == .shortcut)
        model.deferSetup()
        #expect(model.step == .complete)
        let reopened = NativeSetupModel(defaults: defaults, returningUser: true, check: { permissions })
        #expect(reopened.step == .shortcut)
    }
}

@MainActor private final class PermissionProbe {
    var value = NativePermissionSnapshot(microphone: false, accessibility: false, input: false, systemAudio: false)
}
