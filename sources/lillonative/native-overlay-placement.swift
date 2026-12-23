import Foundation
import Combine
import LilloCore
import LilloOverlay

@MainActor
final class NativeOverlayPlacement: ObservableObject {
    @Published private(set) var point: CGPoint?
    private let relativeKey = "nativeLillRelativePosition"
    func adjust(_ value: CGPoint) {
        guard value.x.isFinite, value.y.isFinite else { return }
        point = value
        defaults.set(["x": value.x, "y": value.y], forKey: relativeKey)
        lilloSetRelativePosition(point)
    }

    func restoreDefault() {
        if let saved = defaults.dictionary(forKey: relativeKey) as? [String: Double],
           let x = saved["x"], let y = saved["y"], x.isFinite, y.isFinite {
            adjust(CGPoint(x: x, y: y))
        } else {
            apply()
        }
    }
    func saveDragged(x: Double, y: Double) {
        save(x: x, y: y)
        if let position = lilloRelativePosition(x: x, y: y) { adjust(position) }
    }
    func resetDefault() {
        point = nil
        defaults.removeObject(forKey: relativeKey)
        reset()
        lilloSetRelativePosition(nil)
    }

    static let shared = NativeOverlayPlacement(defaults: .standard,
        legacy: try? Data(contentsOf: LibraryStore.productionDirectory.appendingPathComponent("settings_store.json")),
        restore: { lilloNativeOverlayRestorePosition($0, $1) },
        recenter: { lilloNativeOverlayRecenter() })
    private let defaults: UserDefaults
    private let restore: (Double, Double) -> Bool
    private let recenter: () -> Void
    private let key = "nativeOverlayCustomPosition"
    private let initializedKey = "nativeOverlayCustomPositionInitialized"

    init(defaults: UserDefaults, legacy: Data?, restore: @escaping (Double, Double) -> Bool, recenter: @escaping () -> Void) {
        self.defaults = defaults; self.restore = restore; self.recenter = recenter
        if !defaults.bool(forKey: initializedKey) {
            let object = legacy.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let settings = object?["settings"] as? [String: Any] ?? object
            if defaults.object(forKey: key) == nil,
               let point = settings?["overlay_custom_position"] as? [String: Double],
               let x = point["x"], let y = point["y"], x.isFinite, y.isFinite {
                // Legacy storage adds 76pt ribbon space to its callback's top coordinate.
                defaults.set(["x": x, "y": y - 76], forKey: key)
            }
            defaults.set(true, forKey: initializedKey)
        }
    }
    func apply() {
        guard let point = defaults.dictionary(forKey: key) as? [String: Double],
              let x = point["x"], let y = point["y"], x.isFinite, y.isFinite,
              restore(x, y) else { recenter(); return }
    }
    func save(x: Double, y: Double) {
        guard x.isFinite, y.isFinite else { return }
        defaults.set(["x": x, "y": y], forKey: key)
    }
    func reset() { defaults.removeObject(forKey: key); recenter() }
}
