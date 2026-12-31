import Foundation
import Testing
@testable import LilloCore
@testable import LilloNative

@MainActor
struct ModelRetentionTests {
    @Test func legacyTimeoutImportsWithoutMutatingSourceAndNativeChoiceWins() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("settings_store.json")
        let original = Data(#"{"settings":{"model_unload_timeout":"never"}}"#.utf8)
        try original.write(to: file)
        let suite = "lillo-retention-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var applied: ModelIdlePolicy?
        let model = NativeModelRetention(defaults: defaults, directory: root, apply: { applied = $0 })
        #expect(model.policy == .never && model.policy.duration == nil)
        for _ in 0..<20 {
            model.policy = .immediately
            #expect(applied == .immediately)
            #expect(ModelIdlePolicy.load(defaults: defaults, directory: root).duration == .zero)
            model.policy = .min5
            #expect(NativeModelRetention(defaults: defaults, directory: root, apply: { _ in }).policy.duration == .seconds(300))
        }
        #expect(try Data(contentsOf: file) == original)
    }
}
