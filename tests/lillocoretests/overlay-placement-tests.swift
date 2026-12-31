import Foundation
import Testing
@testable import LilloNative
@testable import LilloOverlay

@MainActor
struct OverlayPlacementTests {
    @Test func changingAnchorClearsCustomPlacementButStartupDoesNot() throws {
        let name = "lillo-placement-anchor-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var resets = 0
        let settings = NativeStartupSettings(defaults: defaults, legacy: nil, production: false,
            resetCustomPosition: { resets += 1 })
        #expect(resets == 0)
        for _ in 0..<20 { settings.overlayPosition = .top; settings.overlayPosition = .bottom }
        #expect(resets == 40)
    }

    @Test func twentyRelaunchesPreservePositionAndResetDoesNotReimportLegacy() throws {
        let name = "lillo-placement-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let legacy = Data(#"{"settings":{"overlay_custom_position":{"x":100,"y":376}}}"#.utf8)
        var applied: [(Double, Double)] = []
        var centered = 0
        func create() -> NativeOverlayPlacement {
            NativeOverlayPlacement(defaults: defaults, legacy: legacy,
                restore: { applied.append(($0, $1)); return true }, recenter: { centered += 1 })
        }
        create().apply()
        #expect(applied.last?.0 == 100 && applied.last?.1 == 300)
        for index in 0..<20 {
            create().save(x: Double(index + 20), y: Double(index + 400))
            create().apply()
            #expect(applied.last?.0 == Double(index + 20) && applied.last?.1 == Double(index + 400))
        }
        create().save(x: .nan, y: 0)
        create().apply()
        #expect(applied.last?.0 == 39 && applied.last?.1 == 419)
        create().reset()
        create().apply()
        #expect(centered == 2 && applied.count == 22)
        #expect(legacy == Data(#"{"settings":{"overlay_custom_position":{"x":100,"y":376}}}"#.utf8))
    }

    @Test func unavailableScreenFallsBackWithoutDeletingSavedPosition() throws {
        let name = "lillo-placement-screen-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var available = false, centered = 0, restored = 0
        let model = NativeOverlayPlacement(defaults: defaults, legacy: nil,
            restore: { _, _ in restored += 1; return available }, recenter: { centered += 1 })
        model.save(x: -800, y: 200)
        model.apply()
        #expect(centered == 1 && restored == 1)
        available = true
        model.apply()
        #expect(centered == 1 && restored == 2)
    }

    @Test func restoreValidatesPillCenterAcrossMultipleDisplays() {
        let primary = CGRect(x: 0, y: 74, width: 1920, height: 980)
        let secondary = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        #expect(restoredOverlayOrigin(x: 800, y: 800, primaryHeight: 1080, screens: [primary]) == CGPoint(x: 765, y: 111))
        #expect(restoredOverlayOrigin(x: -900, y: 300, primaryHeight: 1080, screens: [primary]) == nil)
        #expect(restoredOverlayOrigin(x: -900, y: 300, primaryHeight: 1080, screens: [primary, secondary]) != nil)
        #expect(restoredOverlayOrigin(x: 800, y: 990, primaryHeight: 1080, screens: [primary]) == nil)
        #expect(restoredOverlayOrigin(x: .infinity, y: 800, primaryHeight: 1080, screens: [primary]) == nil)
        #expect(restoredOverlayOrigin(x: 800, y: .nan, primaryHeight: 1080, screens: [primary]) == nil)
    }

    @Test func focusedWindowCoordinatesConvertFromAccessibilityToAppKitSpace() {
        #expect(appKitPointFromAccessibility(CGPoint(x: 2400, y: 300), primaryMaxY: 1080) == CGPoint(x: 2400, y: 780))
        #expect(appKitPointFromAccessibility(CGPoint(x: -900, y: 900), primaryMaxY: 1080) == CGPoint(x: -900, y: 180))
        #expect(appKitRectFromAccessibility(CGRect(x: 1440, y: 0, width: 1440, height: 900), primaryMaxY: 1080) == CGRect(x: 1440, y: 180, width: 1440, height: 900))
    }

    @Test func fullscreenFallbackUsesTheFrontmostWindowBeforeThePrimaryDisplay() {
        let left = OverlayDisplay(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 0, y: 24, width: 1440, height: 852))
        let right = OverlayDisplay(frame: CGRect(x: 1440, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 1440, y: 0, width: 1440, height: 900))
        for index in 0..<100 {
            let expected = index.isMultiple(of: 2) ? right : left
            let resolved = resolveActiveOverlayScreen(
                focusedWindow: nil,
                frontmostWindow: expected.frame,
                pointer: index.isMultiple(of: 2) ? CGPoint(x: 200, y: 200) : CGPoint(x: 2000, y: 200),
                mainScreen: left.visibleFrame,
                displays: [left, right]
            )
            #expect(resolved == expected.visibleFrame)
        }
        #expect(resolveActiveOverlayScreen(focusedWindow: nil, frontmostWindow: nil,
            pointer: CGPoint(x: 2000, y: 200), mainScreen: left.visibleFrame,
            displays: [left, right]) == right.visibleFrame)
    }

    @Test func watchdogRepairsAVisiblePanelLeftOnThePreviousDisplay() {
        let right = CGRect(x: 1440, y: 0, width: 1440, height: 900)
        #expect(overlayNeedsVisibilityRepair(isVisible: true, isOnActiveSpace: true, alpha: 1,
            anchor: CGPoint(x: 720, y: 60), targetScreen: right))
        #expect(!overlayNeedsVisibilityRepair(isVisible: true, isOnActiveSpace: true, alpha: 1,
            anchor: CGPoint(x: 2160, y: 60), targetScreen: right))
    }
}
