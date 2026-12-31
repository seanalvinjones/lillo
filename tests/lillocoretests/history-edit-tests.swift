import Foundation
import Testing
import CSQLite
@testable import LilloCore
@testable import LilloNative

struct HistoryEditTests {
    @Test @MainActor func emptyRecordingStatusStaysOnItsRowAndClearsOnRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = root.appendingPathComponent("empty.wav")
        try Data().write(to: audio)
        let entry = NativeHistoryEntry(NativeHistoryRecord(id: UUID(), created: Date(), audio: audio, raw: "", text: "", completed: false))
        let retry = NativeHistoryRetry(recognize: { url in
            if try Data(contentsOf: url).isEmpty { throw ReduxAudio.EmptyRecording() }
            return "Recovered"
        })
        retry.start(entry, directory: root, automatic: true)
        await retry.wait()
        #expect(retry.notices == [entry.id: "No audio recorded"])
        try Data([1]).write(to: audio)
        retry.start(entry, directory: root)
        await retry.wait()
        #expect(retry.notices.isEmpty)
    }

    @Test func twentySaveRemoveRestoreCyclesKeepAudioAndMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = root.appendingPathComponent("fixture.wav")
        let bytes = Data("synthetic audio".utf8); try bytes.write(to: audio)
        for i in 0..<20 {
            let store = HistoryEdits(directory: root), id = "legacy:\(i)"
            _ = try await store.update(id: id, favourite: true)
            _ = try await store.update(id: id, removed: true)
            let state = try await HistoryEdits(directory: root).snapshot()
            #expect(state[id]?.removed == true && state[id]?.favourite == true)
            _ = try await store.update(id: id, removed: false)
            #expect(try await store.snapshot()[id]?.removed == false)
        }
        #expect(try await HistoryEdits(directory: root).snapshot().count == 20)
        #expect(try Data(contentsOf: audio) == bytes)
        let file = root.appendingPathComponent("native-preferences/history-edits.json")
        let damaged = Data("damaged metadata".utf8); try damaged.write(to: file)
        await #expect(throws: (any Error).self) { try await HistoryEdits(directory: root).update(id: "legacy:1", removed: true) }
        #expect(try Data(contentsOf: file) == damaged)
    }
    @MainActor @Test func orderingAndSavedRemovedFiltersWorkAcrossBothLibraries() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = NativeHistoryActions(directory: root)
        await model.load(); #expect(model.error == nil)
        let native = NativeHistoryRecord(id: UUID(), created: Date(timeIntervalSince1970: 2), audio: root.appendingPathComponent("test.caf"), raw: "two", text: "two", completed: true)
        let legacy = [DictationRecord(id: 1, title: "", text: "one", timestamp: 1), DictationRecord(id: 3, title: "", text: "three", timestamp: 3)]
        #expect(model.entries(native: [native], legacy: legacy).map(\.text) == ["three", "two", "one"])
        await model.update("legacy:3", favourite: true)
        model.savedOnly = true
        #expect(model.entries(native: [native], legacy: legacy).map(\.text) == ["three"])
        await model.update("legacy:3", removed: true)
        #expect(model.entries(native: [native], legacy: legacy).isEmpty)
        #expect(model.lastRemoved == "legacy:3")
        #expect(model.edits["legacy:3"]?.removed == true)
        await model.update("legacy:3", removed: false)
        #expect(model.lastRemoved == nil)
        #expect(model.entries(native: [native], legacy: legacy).count == 1)
    }
    @Test func independentWritersMergeAndLegacyFavouritesAreReadOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 { group.addTask { _ = try await HistoryEdits(directory: root).update(id: "legacy:\(index)", favourite: true) } }
            try await group.waitForAll()
        }
        #expect(try await HistoryEdits(directory: root).snapshot().count == 20)
        let file = root.appendingPathComponent("history.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(file.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "CREATE TABLE transcription_history(id INTEGER,saved BOOLEAN); INSERT INTO transcription_history VALUES(1,1),(2,0);", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let before = try Data(contentsOf: file)
        #expect(try await LibraryStore(directory: root).dictationFavourites() == ["legacy:1":true,"legacy:2":false])
        #expect(try Data(contentsOf: file) == before)
    }
}

@MainActor struct HistoryRetryTests {
    @Test func twentyRetriesPersistAndCopyLastUsesOverrideWithoutTouchingSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let audio = root.appendingPathComponent("synthetic.caf")
        let bytes = Data("synthetic fixture".utf8); try bytes.write(to: audio)
        let history = NativeHistory(root: root.appendingPathComponent("native-recordings"))
        let record = NativeHistoryRecord(id: UUID(), created: Date(), audio: audio, raw: "original", text: "original", completed: true)
        try await history.save(record)
        let source = root.appendingPathComponent("native-recordings/" + record.id.uuidString + "/record.json")
        let sourceBytes = try Data(contentsOf: source)
        for index in 0..<20 {
            let retry = NativeHistoryRetry(recognize: { _ in "replacement \(index)" })
            retry.start(NativeHistoryEntry(record), directory: root); await retry.wait()
            #expect(retry.activeID == nil && retry.notices.isEmpty)
            #expect(await LastTranscriptStore(directory: root).dictation() == "replacement \(index)")
            #expect(try await history.records().first?.text == "replacement \(index)")
        }
        #expect(try Data(contentsOf: source) == sourceBytes)
        #expect(try Data(contentsOf: audio) == bytes)
    }
    @Test func legacyRetryAndEmptyOriginalRecoverThroughLibraryAndCopyLast() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("recordings"), withIntermediateDirectories: true)
        let audio = root.appendingPathComponent("recordings/fixture.wav"); try Data([1,2,3]).write(to: audio)
        let file = root.appendingPathComponent("history.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(file.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "CREATE TABLE transcription_history(id INTEGER,title TEXT,transcription_text TEXT,post_processed_text TEXT,timestamp REAL,file_name TEXT); INSERT INTO transcription_history VALUES(1,'','','',100,'fixture.wav');", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let before = try Data(contentsOf: file)
        let entry = NativeHistoryEntry(DictationRecord(id: 1, title: "", text: "", timestamp: 100))
        let retry = NativeHistoryRetry(recognize: { input in #expect(input == audio); return "Recovered speech" })
        retry.start(entry, directory: root); await retry.wait()
        #expect(retry.notices.isEmpty)
        #expect(try await LibraryStore(directory: root).dictations().first?.text == "Recovered speech")
        #expect(try await LibraryStore(directory: root).latestDictation()?.text == "Recovered speech")
        #expect(await LastTranscriptStore(directory: root).dictation() == "Recovered speech")
        #expect(try Data(contentsOf: file) == before)
        await retry.shutdown()
        retry.start(entry, directory: root); #expect(retry.activeID == nil)
        let missing = NativeHistoryRetry(recognize: { _ in Issue.record("Missing audio reached model"); return "bad" })
        missing.start(NativeHistoryEntry(DictationRecord(id: 2, title: "", text: "", timestamp: 200)), directory: root)
        await missing.wait(); #expect(missing.notices.values.contains("Recording unavailable"))
    }
    @Test func cancelLateReplyEmptyFailureAndBusyLeaveTranscriptUntouched() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let audio = root.appendingPathComponent("synthetic.caf"); try Data([1]).write(to: audio)
        let record = NativeHistoryRecord(id: UUID(), created: Date(), audio: audio, raw: "original", text: "original", completed: true)
        let entry = NativeHistoryEntry(record)
        for _ in 0..<20 {
            var entered = false
            var reply: CheckedContinuation<String, Never>?
            let retry = NativeHistoryRetry(recognize: { _ in
                entered = true
                return await withCheckedContinuation { reply = $0 }
            })
            retry.start(entry, directory: root)
            while !entered { await Task.yield() }
            retry.cancel()
            retry.start(entry, directory: root) // Cannot replace a still-draining owner.
            reply?.resume(returning: "late result"); await retry.wait()
            #expect(retry.activeID == nil && retry.notices.isEmpty)
            #expect(try await HistoryEdits(directory: root).snapshot().isEmpty)
        }
        let empty = NativeHistoryRetry(recognize: { _ in "  " })
        empty.start(entry, directory: root); await empty.wait(); #expect(empty.notices == [entry.id: "No speech detected"])
        let failed = NativeHistoryRetry(recognize: { _ in throw CocoaError(.fileReadCorruptFile) })
        failed.start(entry, directory: root); await failed.wait(); #expect(failed.notices[entry.id] == "Couldn’t transcribe. Try again.")
        let busy = NativeHistoryRetry(recognize: { _ in Issue.record("Busy retry invoked recognizer"); return "bad" }, unavailable: { "Recording is active" })
        busy.start(entry, directory: root); #expect(busy.activeID == nil && busy.notices[entry.id] == "Recording is active")
        #expect(try await HistoryEdits(directory: root).snapshot().isEmpty)
    }
}

extension HistoryEditTests {
    @MainActor @Test func automaticRecoveryWaitsAndProtectsExistingEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = root.appendingPathComponent("fixture.wav")
        try Data([1]).write(to: audio)
        func empty() -> NativeHistoryEntry {
            NativeHistoryEntry(NativeHistoryRecord(id: UUID(), created: Date(), audio: audio, raw: "", text: "", completed: false))
        }
        let missing = empty(), edited = empty(), removed = empty(), racing = empty()
        let store = HistoryEdits(directory: root)
        _ = try await store.update(id: edited.id, transcript: "")
        _ = try await store.update(id: removed.id, removed: true)
        var calls = 0, busy = true
        let retry = NativeHistoryRetry(recognize: { _ in
            calls += 1
            if calls == 2 { _ = try await store.update(id: racing.id, transcript: "My edit") }
            return "Recovered"
        }, unavailable: { busy ? "Busy" : nil })
        let entries = [missing, edited, removed, racing]
        let task = Task { await retry.recover(entries, directory: root) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(calls == 0)
        busy = false
        await task.value
        await retry.recover(entries, directory: root)
        let values = try await store.snapshot()
        #expect(calls == 2)
        #expect(values[missing.id]?.transcript == "Recovered")
        #expect(values[edited.id]?.transcript == "")
        #expect(values[removed.id]?.transcript == nil)
        #expect(values[racing.id]?.transcript == "My edit")
    }
}

extension HistoryEditTests {
    @MainActor @Test func automaticRecoveryWaitsForQuietAndResumesAfterADictation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = root.appendingPathComponent("fixture.wav")
        try Data([1]).write(to: audio)
        let entry = NativeHistoryEntry(NativeHistoryRecord(id: UUID(), created: Date(), audio: audio, raw: "", text: "", completed: false))
        for byDictation in [true, false] {
            var quiet = false, calls = 0, unloads = 0
            let retry = NativeHistoryRetry(recognize: { _ in
                calls += 1
                if calls == 1 { try await Task.sleep(for: .seconds(30)) }
                return ""
            }, quiet: { quiet }, finishedRecovering: { unloads += 1 }, poll: .milliseconds(2))
            let task = Task { await retry.recover([entry], directory: root) }
            try await Task.sleep(for: .milliseconds(40))
            #expect(calls == 0 && unloads == 0)
            quiet = true
            while calls == 0 { try await Task.sleep(for: .milliseconds(2)) }
            if byDictation {
                quiet = false; retry.interrupt()
                try await Task.sleep(for: .milliseconds(40))
                #expect(calls == 1 && unloads == 0)
                quiet = true
            } else { retry.cancel() }
            await task.value
            // The user's own cancel is final; a dictation only postpones the work.
            #expect(calls == (byDictation ? 2 : 1) && unloads == 1)
        }
    }
}
