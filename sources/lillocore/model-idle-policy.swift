import Foundation

public enum ModelIdlePolicy: String, CaseIterable, Identifiable, Sendable {
    case never, immediately, sec15, min2, min5, min10, min15, hour1
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .never: "Keep loaded"
        case .immediately: "Immediately after use"
        case .sec15: "After 15 seconds"
        case .min2: "After 2 minutes"
        case .min5: "After 5 minutes"
        case .min10: "After 10 minutes"
        case .min15: "After 15 minutes"
        case .hour1: "After 1 hour"
        }
    }
    public var duration: Duration? {
        switch self {
        case .never: nil
        case .immediately: .zero
        case .sec15: .seconds(15)
        case .min2: .seconds(120)
        case .min5: .seconds(300)
        case .min10: .seconds(600)
        case .min15: .seconds(900)
        case .hour1: .seconds(3600)
        }
    }
    public static func load(defaults: UserDefaults = .standard, directory: URL = LibraryStore.productionDirectory) -> Self {
        if let stored = defaults.string(forKey: "nativeModelIdlePolicy") { return Self(rawValue: stored) ?? .min5 }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("settings_store.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .min5 }
        let settings = object["settings"] as? [String: Any] ?? object
        return (settings["model_unload_timeout"] as? String).flatMap(Self.init(rawValue:)) ?? .min5
    }
}
