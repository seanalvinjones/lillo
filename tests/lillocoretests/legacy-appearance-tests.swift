import Foundation
import AppKit
import SwiftUI
import CSQLite
import Testing
@testable import LilloCore
@testable import LilloNative

@MainActor
struct LegacyAppearanceTests {
    @Test func systemThemeRestoresAndTracksAppearanceAcrossTwentySwitches() {
        let suite = "lillo-system-theme-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = NativeAppearance(defaults: defaults, directory: URL(fileURLWithPath: "/nonexistent-lillo-test"), observeSystemAppearance: false)
        for _ in 0..<20 {
            model.updateSystemAppearance(NSAppearance(named: .darkAqua)!)
            model.theme = .cream
            #expect(model.colorScheme == .light)
            model.theme = .system
            #expect(model.colorScheme == .dark)
            model.updateSystemAppearance(NSAppearance(named: .aqua)!)
            #expect(model.colorScheme == .light)
            model.theme = .dark
            #expect(model.colorScheme == .dark)
            model.theme = .system
            #expect(model.colorScheme == .light)
        }
    }

    @Test func lillControlsImportReadOnlyAndPersistNormalizedChoicesAcrossTwentyReopens() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("settings_store.json")
        let original = Data(#"{"settings":{"overlay_style":{"width":96,"recording_height":40,"processing_height":32,"background_opacity":0.45,"blur":20,"glass_fill_opacity":0.1,"rim_highlight_opacity":0.5}}}"#.utf8)
        try original.write(to: file)
        let suite = "lillo-lill-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var model = NativeAppearance(defaults: defaults, directory: root)
        for control in NativeAppearance.LillControl.allCases { #expect(model.lillPercent(control) == 50) }
        #expect(model.lillValue(.width) == 96 && model.lillValue(.blur) == 20)
        #expect(model.lillOpacity == 45)
        #expect(model.lillScale == 100)
        model.lillScale = 65
        #expect(NativeAppearance(defaults: defaults, directory: root).lillScale == 65)
        for pass in 1...20 {
            for control in NativeAppearance.LillControl.allCases { model.setLillPercent(control, Double(pass)) }
            model = NativeAppearance(defaults: defaults, directory: root)
            for control in NativeAppearance.LillControl.allCases { #expect(model.lillPercent(control) == Double(pass)) }
            #expect(try Data(contentsOf: file) == original)
        }
        model.setLillPercent(.width, 150)
        model.setLillPercent(.blur, -10)
        #expect(model.lillValue(.width) == 120 && model.lillValue(.blur) == 0)
        model.setLillPercent(.width, .nan)
        #expect(model.lillValue(.width).isFinite)
    }
    @Test func importsAppearanceReadOnlyAndNativeChoicesWinAcrossTwentyReopens() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lillo-appearance-" + UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let origin = root.appendingPathComponent("top/frame")
        let storage = origin.appendingPathComponent("LocalStorage")
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let identity = Data([5, 0, 0, 0, 1]) + Data("tauri".utf8) + Data([9, 0, 0, 0, 1]) + Data("localhost".utf8) + Data([0])
        try (identity + identity).write(to: origin.appendingPathComponent("origin"))
        let database = storage.appendingPathComponent("localstorage.sqlite3")
        var db: OpaquePointer?
        #expect(sqlite3_open(database.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "CREATE TABLE ItemTable(key TEXT UNIQUE,value BLOB); INSERT INTO ItemTable VALUES('lillo-theme',X'6400610072006B00'),('lillo-app-opacity',X'38003500');", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let original = try Data(contentsOf: database)
        let suite = "lillo-appearance-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for _ in 0..<20 {
            let model = NativeAppearance(defaults: defaults, directory: root, legacyAppearanceRoot: root)
            #expect(model.theme == .dark)
            #expect(model.windowOpacity == 85)
        }
        let model = NativeAppearance(defaults: defaults, directory: root, legacyAppearanceRoot: root)
        model.theme = .cream; model.windowOpacity = 63
        let reopened = NativeAppearance(defaults: defaults, directory: root, legacyAppearanceRoot: root)
        #expect(reopened.theme == .cream && reopened.windowOpacity == 63)
        #expect(try Data(contentsOf: database) == original)

        try Data("unrelated origin".utf8).write(to: origin.appendingPathComponent("origin"))
        #expect(LegacyAppearance.read(root: root).theme == nil)
        try (identity + identity).write(to: origin.appendingPathComponent("origin"))
        let other = root.appendingPathComponent("other/frame")
        try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: origin, to: other)
        #expect(LegacyAppearance.read(root: root).theme == nil)
        #expect(try Data(contentsOf: database) == original)
    }

    @Test func absentLegacyDataAndInvalidNativePercentagesAreSafe() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "lillo-appearance-invalid-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(150.0, forKey: "nativeWindowOpacity")
        defaults.set(-20.0, forKey: "nativeLillOpacity")
        let model = NativeAppearance(defaults: defaults, directory: missing)
        #expect(model.theme == .system)
        #expect(model.windowOpacity == 100 && model.lillOpacity == 0)
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }
}
