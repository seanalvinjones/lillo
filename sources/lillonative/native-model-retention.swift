import SwiftUI
import LilloCore

@MainActor
final class NativeModelRetention: ObservableObject {
    static let shared = NativeModelRetention()
    private let defaults: UserDefaults
    private let apply: (ModelIdlePolicy) -> Void
    @Published var policy: ModelIdlePolicy {
        didSet { defaults.set(policy.rawValue, forKey: "nativeModelIdlePolicy"); apply(policy) }
    }
    init(defaults: UserDefaults = .standard, directory: URL = LibraryStore.productionDirectory,
         apply: @escaping (ModelIdlePolicy) -> Void = { _ in
             Task {
                 let timeout = ModelIdlePolicy.load().duration
                 await NativeEngines.recognition.setIdleTimeout(timeout)
                 await NativeStreamingDictation.shared.engine.setIdleTimeout(timeout)
             }
         }) {
        self.defaults = defaults; self.apply = apply
        policy = ModelIdlePolicy.load(defaults: defaults, directory: directory)
    }
}

struct NativeModelRetentionView: View {
    @ObservedObject private var model = NativeModelRetention.shared
    var body: some View {
        NativeSettingRow(title: "Unload Model", description: "Free memory when idle. Active recordings keep the model loaded.", descriptionAsHelp: true) {
            NativeChoice(title: "Unload model", selection: $model.policy, options: ModelIdlePolicy.allCases.map { ($0, $0.label) })
        }
    }
}
