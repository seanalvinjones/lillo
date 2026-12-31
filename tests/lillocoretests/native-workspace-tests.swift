import Foundation
import CSQLite
import Testing
@testable import LilloCore
@testable import LilloNative

struct NativeWorkspaceStoreTests {
    @Test func concurrentSpeakerAndNoteEditsPreserveBothAcrossTwentyReopens() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = LibraryEdits(root: root), second = LibraryEdits(root: root)
        var previous = "Speaker 1"
        for pass in 1...20 {
            let name = "Person \(pass)"
            let current = previous
            async let renamed = first.renameSpeaker(meetingID: "old", speaker: current, name: name, originalSpeakers: ["Speaker 1", "Speaker 2"])
            async let notes = second.update(meetingID: "old", notes: "Notes \(pass)")
            _ = try await (renamed, notes)
            let saved = try await LibraryEdits(root: root).read(meetingID: "old")
            #expect(saved.speakerNames == ["Speaker 1": name])
            #expect(saved.notes == "Notes \(pass)")
            previous = name
        }
    }
    @Test func searchMatchesUnicodeLateTranscriptAndRenamedTitlesBeforeLimit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("meetings"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("meetings/meeting_minutes.sqlite")
        var db: OpaquePointer?
        #expect(sqlite3_open(file.path, &db) == SQLITE_OK)
        let transcript = String(repeating: "Background discussion. ", count: 40) + "Café target is here."
        #expect(sqlite3_exec(db, """
            CREATE TABLE meetings(id TEXT PRIMARY KEY,title TEXT,created_at TEXT);
            CREATE TABLE transcripts(meeting_id TEXT,transcript TEXT,audio_start_time REAL,timestamp TEXT);
            INSERT INTO meetings VALUES('late','Old title','2026-10-20T23:30:00-04:00');
            INSERT INTO meetings VALUES('title','Café removed','2026-10-21T01:00:00Z');
            INSERT INTO transcripts VALUES('late','\(transcript)',0,'now');
            """, nil, nil, nil) == SQLITE_OK)
        for i in 0..<100 {
            #expect(sqlite3_exec(db, "INSERT INTO meetings VALUES('unrelated-\(i)','Unrelated','2026-10-22');", nil, nil, nil) == SQLITE_OK)
        }
        sqlite3_close(db)
        let bytes = try Data(contentsOf: file)
        let edits = LibraryEdits(root: root.appendingPathComponent("native-library-edits"))
        try await edits.update(meetingID: "late", title: "Café renamed")
        try await edits.update(meetingID: "title", title: "No longer matches")
        let library = LibraryStore(directory: root)
        let found = try await library.searchMeetings(query: "CAFÉ", titles: edits.titles(), limit: 1)
        #expect(found.count == 1 && found.first?.id == "late")
        #expect(found.first?.excerpt.contains("Café target") == true)
        #expect((found.first?.excerpt.count ?? 0) <= 282)
        #expect(try await library.searchMeetings(query: "Old title", titles: edits.titles()).isEmpty)
        let results = try await library.searchMeetings(query: "", titles: edits.titles(), limit: 500)
        #expect(results.suffix(2).map(\.id) == ["late", "title"])
        #expect(try Data(contentsOf: file) == bytes)
    }
    @Test func twentyConcurrentMeetingEditsPreserveBothFields() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = NativeMeetings(root: root), second = NativeMeetings(root: root), id = UUID()
        try await first.save(NativeMeeting(id: id, directory: root.appendingPathComponent(id.uuidString), title: "Initial"))
        let editsA = LibraryEdits(root: root.appendingPathComponent("edits")), editsB = LibraryEdits(root: root.appendingPathComponent("edits"))
        for pass in 1...20 {
            async let title = first.edit(id: id, title: "Title \(pass)")
            async let notes = second.edit(id: id, notes: "Notes \(pass)")
            _ = try await (title, notes)
            let saved = try #require(try await first.records().first)
            #expect(saved.title == "Title \(pass)" && saved.notes == "Notes \(pass)")
            async let originalTitle = editsA.update(meetingID: "original", title: "Title \(pass)")
            async let originalNotes = editsB.update(meetingID: "original", notes: "Notes \(pass)")
            _ = try await (originalTitle, originalNotes)
            let edited = try await editsA.read(meetingID: "original")
            #expect(edited.title == "Title \(pass)" && edited.notes == "Notes \(pass)")
        }
    }

    @MainActor @Test func staleWritingFormCannotOverwriteConcurrentChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = NativeWritingSettingsModel(directory: root)
        await model.load()
        var form = model.preferences; form.customWords = ["Lillo"]
        var other = model.preferences
        other.polishingEnabled = false
        try await WritingPreferencesStore(directory: root).save(other)
        await model.save(form)
        #expect(model.error?.contains("changed elsewhere") == true)
        let saved = try await WritingPreferencesStore(directory: root).load()
        #expect(!saved.polishingEnabled && saved.customWords.isEmpty)
        await model.load(force: true)
        form = model.preferences; form.customWords = ["Lillo"]
        await model.save(form)
        #expect(model.error == nil)
        #expect(try await WritingPreferencesStore(directory: root).load() == form)
    }
}

@MainActor
struct NativeWorkspaceCLITests {
    @Test(.enabled(if: lilloCommandInstalled)) func installedCommandsEditNativeAndOriginalMeetingsWithoutMigratingSources() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lillo-workspace-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("meetings"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("meetings/meeting_minutes.sqlite")
        var db: OpaquePointer?
        #expect(sqlite3_open(database.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, """
            CREATE TABLE meetings(id TEXT PRIMARY KEY,title TEXT,created_at TEXT,updated_at TEXT,folder_path TEXT);
            INSERT INTO meetings VALUES('old','Original','2026-10-01','2026-10-01',NULL);
            CREATE TABLE transcripts(id TEXT,meeting_id TEXT,transcript TEXT,speaker TEXT,audio_start_time REAL,timestamp TEXT);
            CREATE TABLE lillo_workspace(meeting_id TEXT,user_notes TEXT,enhanced_notes TEXT);
            INSERT INTO lillo_workspace VALUES('old','My original notes','');
            INSERT INTO transcripts VALUES('t1','old','The launch is Friday.','Speaker 1',0,'2026-10-01');
            INSERT INTO transcripts VALUES('t2','old','Budget remains open.','Speaker 2',1,'2026-10-01');
            INSERT INTO transcripts VALUES('t3','old','An overlapping conversation.','Overlapping speakers',2,'2026-10-01');
            """, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let originalBytes = try Data(contentsOf: database)
        let id = UUID(), nativeID = "native:" + id.uuidString
        let store = NativeMeetings(root: root.appendingPathComponent("native-meetings"))
        var nativeMeeting = NativeMeeting(id: id, directory: root.appendingPathComponent("native-meetings/" + id.uuidString), title: "Native")
        nativeMeeting.segments = [NativeMeetingSegment(source: "microphone", start: 0, end: 1, text: "The launch is Friday.")]
        try await store.save(nativeMeeting)
        let suite = "lillo-workspace-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let models = NativeModelSettings(runtime: NativeModelRuntime(initial: .redux, defaults: defaults,
            unavailableReason: { nil }, supportsAdditionalModels: { true }, replace: { _ in }, warm: {}))
        let generation = NativeGeneration(directory: root, notes: { _, template in "Draft \(template.rawValue): launch Friday." },
            questions: LocalQuestions(complete: { _, _ in MeetingAnswer(text: "Friday.", quotes: ["The launch is Friday."]) }))
        let recycleRoot = root.appendingPathComponent("test-trash")
        let router = NativeControlRouter(models: models, state: { [:] }, skip: {}, cancel: {},
            workspace: NativeWorkspaceCommands(directory: root, recycleRoot: recycleRoot), generation: generation)
        let server = try LocalControlServer(directory: URL(fileURLWithPath: "/tmp/lillo-workspace-" + UUID().uuidString)) { await router.handle($0) }
        defer { router.stop(); server.stop() }
        let endpoint = server.endpoint
        func cli(_ args: [String], succeeds: Bool = true, input: Data? = nil) async throws -> Any {
            let (status, data) = try await Task.detached {
                let process = Process(), pipe = Pipe(), stdin = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = ["lillo", "--json"] + args
                var environment = ProcessInfo.processInfo.environment
                environment["LILLO_CONTROL_SOCKET"] = endpoint.path; environment["LILLO_NATIVE_DATA"] = root.path
                environment["LILLO_MEETINGS_DB"] = database.path
                environment["LILLO_HISTORY_DB"] = root.appendingPathComponent("history.db").path
                process.environment = environment; process.standardOutput = pipe; process.standardInput = stdin
                try process.run()
                if let input { try stdin.fileHandleForWriting.write(contentsOf: input) }
                try stdin.fileHandleForWriting.close()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return (process.terminationStatus, data)
            }.value
            #expect((status == 0) == succeeds)
            return try JSONSerialization.jsonObject(with: data)
        }
        let notesFile = root.appendingPathComponent("test-notes.txt")
        try "Café meeting notes\nKeep the original audio.".write(to: notesFile, atomically: true, encoding: .utf8)
        for meetingID in ["old", nativeID] {
            _ = try await cli(["meeting", "rename", meetingID, "Renamed"])
            _ = try await cli(["meeting", "notes", meetingID, "--file", notesFile.path])
            let value = try #require(try await cli(["meeting", "notes", meetingID]) as? [String: Any])
            #expect(value["user_notes"] as? String == "Café meeting notes\nKeep the original audio.")
        }
        #expect(try await store.records().first?.title == "Renamed")
        for meetingID in ["old", nativeID] {
            let draft = try #require(try await cli(["meeting", "generate", meetingID, "--template", "sales"]) as? [String: Any])
            #expect(draft["enhanced_notes"] as? String == "Draft sales: launch Friday.")
            let saved = try #require(try await cli(["meeting", "notes", meetingID]) as? [String: Any])
            #expect(saved["enhanced_notes"] as? String == "Draft sales: launch Friday.")
            if meetingID == nativeID {
                let detailModel = NativeMeetingModel(directory: root)
                #expect(try await detailModel.generatedDraft(for: id) == "Draft sales: launch Friday.")
            }
            #expect(saved["user_notes"] as? String == "Café meeting notes\nKeep the original audio.")
            _ = try await cli(["meeting", "ask", meetingID, "When is launch?"], succeeds: false)
            let history = try await MeetingAnswers(root: root.appendingPathComponent("native-meeting-answers")).read(meetingID: meetingID)
            #expect(history.isEmpty)
        }
        _ = try await cli(["meeting", "ask-library", "When is launch?"], succeeds: false)
        let exported = try #require(try await cli(["meeting", "transcript", "old"]) as? [String: Any])
        #expect((exported["meeting"] as? [String: Any])?["title"] as? String == "Renamed")
        let search = try #require(try await cli(["meeting", "list", "--search", "Renamed"]) as? [String: Any])
        #expect((search["meetings"] as? [[String: Any]])?.count == 2)
        let request = Data((#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search_meetings","arguments":{"query":"Renamed"}}}"# + "\n").utf8)
        let mcp = try #require(try await cli(["mcp"], input: request) as? [String: Any])
        let content = try #require((mcp["result"] as? [String: Any])?["content"] as? [[String: Any]])
        let text = try #require(content.first?["text"] as? String)
        let matches = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect((matches["meetings"] as? [[String: Any]])?.count == 2)
        #expect(try await LibraryEdits(root: root.appendingPathComponent("native-library-edits")).read(meetingID: "old").title == "Renamed")
        #expect(!NativeWorkspaceCommands.operations.contains("snippets.save"))
        _ = try await cli(["meeting", "notes", "missing"], succeeds: false)
        _ = try await cli(["meeting", "notes", "native:../../other"], succeeds: false)
        var previous = "Speaker 1"
        for pass in 1...20 {
            let name = "Café Person \(pass)"
            _ = try await cli(["meeting", "name-speaker", "old", previous, name])
            let transcript = try await LibraryStore(directory: root).transcript(meetingID: "old")
            #expect(transcript.contains(name + "\nThe launch is Friday."))
            #expect(!transcript.contains(previous + "\n"))
            let exported = try #require(try await cli(["meeting", "transcript", "old"]) as? [String: Any])
            #expect((exported["transcript"] as? String)?.contains(name + ": The launch is Friday.") == true)
            previous = name
        }
        for (speaker, name) in [(previous, "Speaker 2"), (previous, "Invalid: name"),
                                (previous, " \n "), ("missing", "Nobody"), ("Overlapping speakers", "Person")] {
            _ = try await cli(["meeting", "name-speaker", "old", speaker, name], succeeds: false)
        }
        _ = try await cli(["meeting", "name-speaker", nativeID, "System audio", "Person"], succeeds: false)
        nativeMeeting.status = .complete
        try await store.save(nativeMeeting)
        let speakerFile = nativeMeeting.directory.appendingPathComponent("speaker-evidence.json")
        let evidence = MeetingSpeakerEvidence(meetingID: id, created: Date(), timingIsEstimated: false,
            intervals: [.init(track: "microphone", speaker: "S1", start: 0, end: 1),
                        .init(track: "system", speaker: "S1", start: 0, end: 1)])
        let evidenceBytes = try JSONEncoder().encode(evidence)
        try evidenceBytes.write(to: speakerFile)
        let speakerService = MeetingSpeakerAnalysis(root: root.appendingPathComponent("native-meetings"), analyze: { _ in [] })
        var nativeSpeaker = "microphone:S1"
        for pass in 1...20 {
            let name = "Native person \(pass)"
            _ = try await cli(["meeting", "name-speaker", nativeID, nativeSpeaker, name])
            #expect(try await speakerService.names(for: evidence) == ["microphone:S1": name])
            nativeSpeaker = name
        }
        #expect(try Data(contentsOf: speakerFile) == evidenceBytes)
        #expect(try await LibraryStore(directory: root).transcript(meetingID: "old").contains(previous))
        _ = try await cli(["meeting", "remove", nativeID, "--yes"])
        _ = try await cli(["meeting", "remove", "old", "--yes"])
        #expect(try await store.records().isEmpty)
        #expect(FileManager.default.fileExists(atPath: recycleRoot.appendingPathComponent(id.uuidString).path))
        #expect(try await LibraryEdits(root: root.appendingPathComponent("native-library-edits")).read(meetingID: "old").removed == true)
        #expect(try Data(contentsOf: database) == originalBytes)
    }
}
