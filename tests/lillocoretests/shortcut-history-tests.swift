import Foundation
import Testing
@testable import LilloCore

struct ShortcutHistoryTests {
    @Test func doubleTapKeepsOneRecordingThroughReleaseAndLongPauses() {
        var gesture = DictationGesture()
        #expect(gesture.press(at: 0) == .start)
        #expect(gesture.release(at: 0.1) == nil)
        #expect(gesture.press(at: 0.2) == nil)
        #expect(gesture.release(at: 0.3) == nil)
        #expect(gesture.advance(to: 600) == nil)
        #expect(gesture.active && gesture.latched)
        #expect(gesture.press(at: 601) == .stop)
        #expect(gesture.release(at: 601.1) == nil)
        #expect(!gesture.active)
    }
    @Test func twentyHandsFreeDoubleTapsHonorAStandardMacInterval() {
        for pass in 0..<20 {
            let start = Double(pass * 10)
            var gesture = DictationGesture(doubleTapInterval: 0.5)
            #expect(gesture.press(at: start) == .start)
            #expect(gesture.release(at: start + 0.12) == nil)
            #expect(gesture.press(at: start + 0.48) == nil)
            #expect(gesture.release(at: start + 0.56) == nil)
            #expect(gesture.active && gesture.latched)
            #expect(gesture.advance(to: start + 60) == nil)
            #expect(gesture.press(at: start + 61) == .stop)
            #expect(!gesture.active && !gesture.latched)
        }
    }
    @Test func heldReleaseStopsImmediatelyAndQuickTapExpiresOnce() {
        var gesture = DictationGesture()
        #expect(gesture.press(at: 0) == .start)
        #expect(gesture.advance(to: 600) == nil)
        #expect(gesture.release(at: 601) == .stop)
        #expect(gesture.press(at: 602) == .start)
        #expect(gesture.release(at: 602.1) == nil)
        #expect(gesture.advance(to: 602.59) == nil)
        #expect(gesture.advance(to: 602.61) == .stop)
        #expect(gesture.advance(to: 603) == nil)
    }
    @Test func toggleAndCancellationDoNotStopTheNextRecording() {
        var gesture = DictationGesture()
        gesture.holdToTalk = false
        #expect(gesture.press(at: 0) == .start)
        #expect(gesture.release(at: 0.1) == nil)
        #expect(gesture.press(at: 1) == .stop)
        #expect(gesture.release(at: 1.1) == nil)
        gesture.holdToTalk = true
        #expect(gesture.press(at: 2) == .start)
        #expect(gesture.release(at: 2.1) == nil)
        gesture.reset()
        #expect(gesture.press(at: 3) == .start)
        #expect(gesture.advance(to: 4) == nil)
        #expect(gesture.active)
    }
    @Test func damagedMetadataDoesNotHideAudioOrOtherHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), store = NativeHistory(root: root)
        try await store.save(NativeHistoryRecord(id: id, created: Date(), audio: root.appendingPathComponent("one.caf"), raw: "saved", text: "saved", completed: true))
        let recoveredID = UUID(), directory = root.appendingPathComponent(recoveredID.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([0]).write(to: directory.appendingPathComponent("audio.caf"))
        try Data("invalid".utf8).write(to: directory.appendingPathComponent("record.json"))
        try Data("recover this".utf8).write(to: directory.appendingPathComponent("source-transcript.txt"))
        let result = try await store.records()
        #expect(result.count == 2)
        #expect(result.first { $0.id == recoveredID }?.text == "recover this")
        #expect(result.first { $0.id == recoveredID }?.completed == false)
    }
    @Test func holdsAcrossLongPausesAndStopsOnlyOnRelease() {
        var hold = HoldShortcut(Shortcut("fn")!)
        #expect(hold.update(key: nil, down: true, modifiers: .fn) == .start)
        for _ in 0..<100 {
            #expect(hold.update(key: 0, down: true, modifiers: .fn) == nil)
            #expect(hold.held)
        }
        // Another modifier going up must not end the recording.
        #expect(hold.update(key: nil, down: false, modifiers: .fn) == nil)
        #expect(hold.update(key: nil, down: false, modifiers: []) == .stop)
        #expect(!hold.held)
        #expect(hold.update(key: nil, down: true, modifiers: .fn) == .start)
    }

    @Test func optionSpaceIgnoresRepeatAndReleasesIfModifierLeavesFirst() {
        var hold = HoldShortcut(Shortcut("option+space")!)
        #expect(hold.update(key: 49, down: true, modifiers: .option) == .start)
        #expect(hold.update(key: 49, down: true, modifiers: .option, repeatKey: true) == nil)
        #expect(hold.update(key: nil, down: false, modifiers: []) == .stop)
        #expect(hold.update(key: 49, down: false, modifiers: []) == nil)
        #expect(Shortcut("fn+home")?.matches(key: 115, modifiers: .fn) == true)
        #expect(Shortcut("unknown-key") == nil)
    }

    @Test func durableHistorySurvivesNewStoreAndUpdatesOneRecord() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), date = Date(), audio = root.appendingPathComponent("audio.caf")
        let store = NativeHistory(root: root)
        try await store.save(NativeHistoryRecord(id: id, created: date, audio: audio, raw: "hello um world", text: "hello um world", completed: false))
        #expect(try await NativeHistory(root: root).records().first?.raw == "hello um world")
        try await store.save(NativeHistoryRecord(id: id, created: date, audio: audio, raw: "hello um world", text: "Hello, world.", completed: true))
        let saved = try await NativeHistory(root: root).records()
        #expect(saved.count == 1)
        #expect(saved.first?.text == "Hello, world.")
        #expect(saved.first?.completed == true)
        #expect(saved.first?.raw == "hello um world")
    }
}
