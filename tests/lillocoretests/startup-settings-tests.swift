import AppKit
import Foundation
import Testing
import Combine
import LilloOverlay
@testable import LilloNative

@MainActor
struct StartupSettingsTests {
    @Test func hiddenStartupCreatesOnlyOneWindowAndNeverChoosesOverlay() {
        var created = 0
        let overlay = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        overlay.identifier = NSUserInterfaceItemIdentifier("lill")
        overlay.isReleasedWhenClosed = false
        let main = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        main.identifier = NSUserInterfaceItemIdentifier("main")
        main.isReleasedWhenClosed = false
        defer { main.close(); overlay.close() }
        let presenter = NativeMainWindowPresenter(windows: { [overlay] }, create: { created += 1; return main })
        for _ in 0..<20 {
            #expect(presenter.window() === main)
            #expect(!main.isVisible && !overlay.isVisible)
        }
        #expect(created == 1)
        let existing = NativeMainWindowPresenter(windows: { [overlay, main] }, create: { created += 1; return main })
        for _ in 0..<20 { #expect(existing.window() === main) }
        #expect(created == 1)
    }

    @Test func overlayPositionImportsAndPersistsWithoutTouchingOldSettings() throws {
        let suite = "lillo-overlay-position-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = Data(#"{"settings":{"overlay_position":"top"}}"#.utf8)
        var applied: [LilloOverlayPosition] = []
        let model = NativeStartupSettings(defaults: defaults, legacy: legacy, production: false, applyOverlayPosition: { applied.append($0) })
        #expect(model.overlayPosition == .top && applied == [.top])
        for _ in 0..<20 {
            for value in LilloOverlayPosition.allCases {
                model.overlayPosition = value
                let reopened = NativeStartupSettings(defaults: defaults, legacy: legacy, production: false)
                #expect(reopened.overlayPosition == value)
                #expect(applied.last == value)
            }
        }
    }

    @Test func unchangedLoginRefreshDoesNotInvalidateSceneAcrossTwentyAppearances() {
        let model = NativeStartupSettings(legacy: nil, production: false,
            login: NativeLoginRuntime(status: { .disabled }, enable: {}, disable: {}))
        var invalidations = 0
        let observation = model.objectWillChange.sink { invalidations += 1 }
        for _ in 0..<20 { model.refreshLogin() }
        #expect(invalidations == 0)
        withExtendedLifetime(observation) {}
    }

    @Test func menuBarPreferenceImportsAndPersistsAcrossTwentyReopens() throws {
        let suite = "lillo-menu-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = Data(#"{"settings":{"show_tray_icon":false}}"#.utf8)
        let runtime = NativeLoginRuntime(status: { .disabled }, enable: {}, disable: {})
        let settings = NativeStartupSettings(defaults: defaults, legacy: legacy, production: false, login: runtime)
        #expect(!settings.showMenuBarIcon)
        for pass in 0..<20 {
            settings.showMenuBarIcon = pass % 2 == 0
            let reopened = NativeStartupSettings(defaults: defaults, legacy: legacy, production: false, login: runtime)
            #expect(reopened.showMenuBarIcon == settings.showMenuBarIcon)
        }
    }

    @Test func hiddenPreferenceImportsReadOnlyAndExplicitFalseSurvivesTwentyReopens() throws {
        let suite = "lillo-startup-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = Data(#"{"settings":{"start_hidden":true,"autostart_enabled":true}}"#.utf8)
        let login = NativeLoginRuntime(status: { .disabled }, enable: {}, disable: {})
        let settings = NativeStartupSettings(defaults: defaults, legacy: legacy, production: false, login: login)
        #expect(settings.startHidden)
        #expect(!settings.loginEnabled)
        settings.startHidden = false
        for _ in 0..<20 {
            let reopened = NativeStartupSettings(defaults: defaults, legacy: legacy, production: false, login: login)
            #expect(!reopened.startHidden)
            #expect(!reopened.suppressWindow(arguments: []))
            #expect(reopened.suppressWindow(arguments: ["--start-hidden"]))
        }
        #expect(defaults.bool(forKey: "nativeStartHidden") == false)
    }

    @Test func previewNeverRegistersLoginAndProductionReflectsActualStatus() {
        var calls = 0
        var status = NativeLoginStatus.disabled
        let runtime = NativeLoginRuntime(status: { status }, enable: { calls += 1; status = .approvalRequired }, disable: { calls += 1; status = .disabled })
        let preview = NativeStartupSettings(legacy: nil, production: false, login: runtime)
        preview.setLoginEnabled(true)
        #expect(calls == 0)
        let production = NativeStartupSettings(legacy: nil, production: true, login: runtime)
        production.setLoginEnabled(true)
        #expect(calls == 1)
        #expect(!production.loginEnabled)
        #expect(production.loginStatus == .approvalRequired)
        status = .enabled
        production.refreshLogin()
        #expect(production.loginEnabled)
        production.setLoginEnabled(false)
        #expect(!production.loginEnabled)
        #expect(calls == 2)
    }

    @Test func registrationFailureDoesNotDisplayFalseSuccess() {
        struct Failure: Error {}
        let model = NativeStartupSettings(legacy: nil, production: true,
            login: NativeLoginRuntime(status: { .disabled }, enable: { throw Failure() }, disable: {}))
        model.setLoginEnabled(true)
        #expect(!model.loginEnabled)
        #expect(model.error != nil)
    }
}
