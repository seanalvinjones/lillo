import AppKit
import SwiftUI
import Testing
import LilloCore
import LilloOverlay
@testable import LilloNative

struct WritingSettingsRenderTests {
    @MainActor @Test func collapsedMeetingCardHasAVisibleBorderAndHistoryCopyIsConcise() throws {
        let renderer = ImageRenderer(content: Color.clear.frame(width: 220, height: 44)
            .modifier(NativeMeetingSurface()).environment(\.colorScheme, .light))
        let image = try #require(renderer.nsImage)
        let tiff = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        var visibleBorderPixels = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide where bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0 > 0.01 {
                visibleBorderPixels += 1
            }
        }
        #expect(visibleBorderPixels > 100)
        #expect(NativeLibraryCopy.historyTitle == "History")
        #expect(NativeLibraryCopy.historyHelp == "Missed a paste? Copy it here or use Copy Last Dictation.")
        #expect(NativeLibraryCopy.historyHelp.count < 80)
    }


    @MainActor @Test func pairedVocabularyPersistsAndAppliesWithoutChangingOtherPreferences() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = NativeWritingSettingsModel(directory: root)
        await model.load()
        for pass in 0..<20 {
            var value = model.preferences
            value.customWords = try NativeVocabularyRule.adding(spoken: "test phrase \(pass)", written: "Brand\(pass)", to: value.customWords)
            await model.save(value)
            #expect(model.error == nil)
        }
        let reopened = NativeWritingSettingsModel(directory: root)
        await reopened.load()
        #expect(reopened.preferences.customWords.count == 20)
        #expect(reopened.preferences.prepare("test phrase 19").text == "Brand19")
        #expect(throws: (any Error).self) { try NativeVocabularyRule.adding(spoken: "other", written: "brand19", to: reopened.preferences.customWords) }
        #expect(throws: (any Error).self) { try NativeVocabularyRule.adding(spoken: "a=>b", written: "word", to: []) }
        #expect(throws: (any Error).self) { try NativeVocabularyRule.adding(spoken: String(repeating: "x", count: 81), written: "word", to: []) }
        #expect(NativeVocabularyRule("Lillo").spoken == "Lillo")
        #expect(NativeVocabularyRule(" charge bee => Chargebee ").written == "Chargebee")
        var removed = reopened.preferences
        removed.customWords.removeAll { $0 == "test phrase 19=>Brand19" }
        await reopened.save(removed)
        #expect(reopened.preferences.customWords.count == 19)
    }

    @MainActor @Test func scrollChromeRemovesOnlyItsOwnGutters() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        scroll.documentView = document
        let probe = NativeScrollChrome.Probe(frame: .zero)
        document.addSubview(probe)
        probe.apply()
        #expect(!scroll.hasVerticalScroller && !scroll.hasHorizontalScroller)
        #expect(scroll.scrollerStyle == .overlay)
        #expect(scroll.documentView === document && document.frame.height == 600)
        #expect(scroll.window == nil)
    }
    @MainActor @Test func inlineGlassNeverCreatesBehindWindowBlur() throws {
        let scene = try #require(NativeVisualAssets.image("lillo-station.webp"))
        func effects(_ view: NSView) -> [NSVisualEffectView] {
            (view as? NSVisualEffectView).map { [$0] } ?? view.subviews.flatMap(effects)
        }
        for phase in ["recording", "processing", "pasted"] {
            for scale in [0.5, 1.0] {
                let size = CGSize(width: 500 / scale, height: 300 / scale)
                let view = NSHostingView(rootView: LilloAppearancePreview(phase: phase, width: 108,
                    recordingHeight: 38, processingHeight: 32, backgroundOpacity: 0.25,
                    blur: 18, glassFillOpacity: 0.08, rimHighlightOpacity: 0.5,
                    scene: Image(nsImage: scene), sceneSize: size).scaleEffect(scale))
                view.frame = CGRect(x: 0, y: 0, width: 500, height: 300)
                view.layoutSubtreeIfNeeded()
                #expect(!effects(view).contains { $0.blendingMode == .behindWindow })
                #expect(view.window == nil)
            }
        }
    }

    @MainActor @Test func originalAppFontsAreRegisteredWithoutSystemFallback() {
        #expect(NativeTypography.loadedOriginalFonts)
        #expect(NativeTypography.editor().fontName == "Inter-Regular", "Body copy uses Inter Regular")
    }
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"] != nil))
    func appearanceUsesActualLillWithoutCreatingAnOverlayWindow() async throws {
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let suite = "lillo-style-preview-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = NativeAppearance(defaults: defaults, directory: output.appendingPathComponent("missing-source"))
        let application = NSApplication.shared
        let before = Set(application.windows.map(\.windowNumber))
        func snapshot<V: View>(_ content: V, name: String, height: CGFloat, dark: Bool) throws {
            let view = NSHostingView(rootView: content.padding(28).frame(width: 560, height: height, alignment: .topLeading)
                .background(dark ? Color(white: 0.065) : .white).environment(\.colorScheme, dark ? .dark : .light))
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.frame = NSRect(x: 0, y: 0, width: 560, height: height)
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent(name + ".png"))
            #expect(view.window == nil && data.count > 1000)
        }
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            try snapshot(NativeLillAppearanceSettings(appearance: model), name: "lill-controls-" + mode, height: 1300, dark: dark)
            for phase in ["recording", "processing", "pasted"] {
                let preview = LilloAppearancePreview(phase: phase, width: model.lillValue(.width),
                    recordingHeight: model.lillValue(.recordingHeight), processingHeight: model.lillValue(.processingHeight),
                    backgroundOpacity: model.lillOpacity / 100, blur: model.lillValue(.blur),
                    glassFillOpacity: model.lillValue(.glassFill), rimHighlightOpacity: model.lillValue(.rimHighlight))
                try snapshot(preview, name: "lill-preview-\(phase)-\(mode)", height: 160, dark: dark)
            }
        }
        #expect(Set(application.windows.map(\.windowNumber)) == before)
        #expect(defaults.object(forKey: "nativeLillControls") == nil, "Rendering a preview must not save preferences")
    }
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"] != nil))
    func writingSettingsRenderWithoutProductionDataOrWindows() async throws {
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var preferences = WritingPreferences()
        preferences.customWords = ["Lillo", "charge bee => Chargebee"]
        try await WritingPreferencesStore(directory: root).save(preferences)
        let file = root.appendingPathComponent("native-preferences/writing.json")
        let before = try Data(contentsOf: file)
        let model = NativeWritingSettingsModel(directory: root)
        await model.load()
        #expect(model.loaded)
        for expanded in [false, true] {
            for dark in [false, true] {
                let height: CGFloat = 1700
                let view = NSHostingView(rootView: NativeWritingSettingsView(model: model, expanded: expanded)
                    .padding(28).frame(width: 560, height: height, alignment: .topLeading)
                    .background(dark ? Color(white: 0.065) : Color(red: 0.97, green: 0.96, blue: 0.94))
                    .environment(\.colorScheme, dark ? .dark : .light))
                view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                view.frame = NSRect(x: 0, y: 0, width: 560, height: height)
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
                view.layoutSubtreeIfNeeded()
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let data = try #require(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: output.appendingPathComponent("writing-\(expanded ? "expanded" : "collapsed")-\(dark ? "dark" : "light").png"))
                #expect(view.window == nil)
                #expect(data.count > 1000)
            }
        }
        for dark in [false, true] {
            let view = NSHostingView(rootView: NativeVocabularyEditor(model: model).padding(16)
                .frame(width: 432, height: 260, alignment: .topLeading)
                .background(dark ? Color(white: 0.065) : .white)
                .environment(\.colorScheme, dark ? .dark : .light))
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.frame = NSRect(x: 0, y: 0, width: 432, height: 260)
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent("vocabulary-\(dark ? "dark" : "light").png"))
            #expect(view.window == nil)
        }
        #expect(try Data(contentsOf: file) == before)
    }
}
