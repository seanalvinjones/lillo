import AppKit
import SwiftUI
import Testing
@testable import LilloNative

struct ModelCatalogRenderTests {
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"] != nil))
    func catalogAndPreparationRenderWithoutModelOperations() throws {
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let suite = "lillo-model-render-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = NativeModelRuntime(initial: .redux, defaults: defaults, unavailableReason: { nil },
            supportsAdditionalModels: { true }, replace: { _ in Issue.record("Rendering switched model") },
            warm: { Issue.record("Rendering loaded model") }, cachedModels: { [.redux] })
        let models = NativeModelSettings(runtime: runtime)
        func render<V: View>(_ content: V, _ name: String, dark: Bool, height: CGFloat) throws {
            let view = NSHostingView(rootView: content.padding(28)
                .frame(width: 490, height: height, alignment: .topLeading)
                .background(NativePalette.background(dark ? .dark : .light))
                .environment(\.colorScheme, dark ? .dark : .light))
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.frame = NSRect(x: 0, y: 0, width: 490, height: height)
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent(name + ".png"))
            #expect(view.window == nil && data.count > 1000)
        }
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            try render(NativeModelCatalog(models: models), "model-catalog-" + suffix, dark: dark, height: 740)
            try render(NativeModelCard(model: .v3, active: false, downloaded: false, preparing: true,
                disabled: true, canRemove: false, preparationLabel: "Downloading model files: 3 of 8",
                select: {}, remove: {}, cancel: {}), "model-preparing-" + suffix, dark: dark, height: 240)
        }
        #expect(models.selected == .redux && models.preparing == nil)
    }
}
