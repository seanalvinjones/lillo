import AppKit
import SwiftUI
import Testing
@testable import LilloNative

@MainActor struct RecognitionLanguageTests {
    @Test func legacyImportAndNativeOverridePreserveOriginalData() throws {
        let suite = "lillo-language-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = Data("{\"settings\":{\"selected_language\":\"zh-Hant\"}}".utf8)
        let preference = NativeRecognitionLanguagePreference(defaults: defaults, legacy: legacy)
        #expect(preference.value == "zh-Hant")
        #expect(defaults.object(forKey: NativeRecognitionLanguagePreference.key) == nil)
        for i in 0..<20 {
            let value = NativeRecognitionLanguagePreference.codes[i % NativeRecognitionLanguagePreference.codes.count]
            #expect(preference.set(value))
            #expect(NativeRecognitionLanguagePreference(defaults: defaults, legacy: legacy).value == value)
        }
        #expect(legacy == Data("{\"settings\":{\"selected_language\":\"zh-Hant\"}}".utf8))
        let last = preference.value
        #expect(!preference.set("unsupported"))
        #expect(preference.value == last)
    }
    @Test func changingLanguageWhileBusyLeavesTheCurrentPreferenceIntact() throws {
        let suite = "lillo-language-busy-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = NativeRecognitionLanguagePreference(defaults: defaults)
        var busy = true
        let model = NativeRecognitionLanguageSettings(preference: preference, unavailable: { busy ? "Recording is active" : nil })
        for i in 0..<20 {
            busy = true
            let old = model.language
            let next = i.isMultiple(of: 2) ? "en" : "ja"
            model.select(next)
            #expect(model.language == old && preference.value == old)
            busy = false; model.select(next)
            #expect(model.language == next && preference.value == next && model.error == nil)
        }
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"] != nil))
    func languageControlRendersWithoutProductionPreferences() throws {
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let suite = "lillo-language-render-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = NativeRecognitionLanguagePreference(defaults: defaults)
        let model = NativeRecognitionLanguageSettings(preference: preference)
        for dark in [false, true] {
            let view = NSHostingView(rootView: NativeRecognitionLanguageView(model: model).padding(24)
                .frame(width: 560, height: 180, alignment: .topLeading)
                .background(NativePalette.background(dark ? .dark : .light))
                .environment(\.colorScheme, dark ? .dark : .light))
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.frame = NSRect(x: 0, y: 0, width: 560, height: 180)
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent("recognition-language-\(dark ? "dark" : "light").png"))
            #expect(view.window == nil && data.count > 1000)
        }
        #expect(defaults.object(forKey: NativeRecognitionLanguagePreference.key) == nil)
    }
}
