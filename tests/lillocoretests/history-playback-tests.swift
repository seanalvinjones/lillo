import Foundation
import Testing
import CSQLite
import LilloCore
@testable import LilloNative

struct HistoryPlaybackTests {
    @MainActor @Test func twentyPlaybackCyclesPauseSeekAndSwitchWithoutPlayingRealAudio() {
        var playing = false, location = 0.0, opens = 0, pauses = 0
        let model = NativeHistoryPlayback { _ in
            opens += 1
            return NativePlaybackHandle(duration: 10, play: { playing = true; return true },
                pause: { pauses += 1; playing = false }, seek: { location = $0 },
                position: { location }, playing: { playing })
        }
        defer { model.stop() }
        let url = URL(fileURLWithPath: "/synthetic/no-audio.wav")
        for index in 0..<20 {
            model.toggle(id: "\(index)", url: url)
            #expect(model.isPlaying)
            model.seek(4); #expect(location == 4 && model.position == 4)
            model.seek(.nan); #expect(model.position == 4)
            model.toggle(id: "\(index)", url: url); #expect(!model.isPlaying)
            model.toggle(id: "\(index)", url: url); #expect(model.isPlaying)
            model.seek(40); #expect(model.position == 10)
            model.stop(); #expect(!model.isPlaying && model.activeID == nil)
        }
        #expect(opens == 20 && pauses == 40)
    }
    @MainActor @Test func failedPlaybackCanRetryAndKeepsAnError() {
        var attempts = 0
        let model = NativeHistoryPlayback { _ in attempts += 1; throw CocoaError(.fileNoSuchFile) }
        for _ in 0..<2 { model.toggle(id: "missing", url: URL(fileURLWithPath: "/missing")) }
        #expect(attempts == 2 && model.error != nil && !model.isPlaying)
        model.stop()
    }
    @Test func legacyAudioResolutionIsReadOnlyAndRejectsEscapingPaths() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("recordings"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = root.appendingPathComponent("recordings/fixture.wav")
        try Data("synthetic fixture".utf8).write(to: audio)
        let file = root.appendingPathComponent("history.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(file.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "CREATE TABLE transcription_history(id INTEGER, file_name TEXT); INSERT INTO transcription_history VALUES(1,'fixture.wav'),(2,'../outside.wav'),(3,'missing.wav');", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let before = try Data(contentsOf: file)
        let store = LibraryStore(directory: root)
        #expect(try await store.dictationAudio(id: 1) == audio.resolvingSymlinksInPath())
        #expect(try await store.dictationAudio(id: 2) == nil)
        #expect(try await store.dictationAudio(id: 3) == nil)
        #expect(try Data(contentsOf: file) == before)
    }
}
