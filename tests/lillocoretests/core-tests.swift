import Testing
import Foundation
import CSQLite
@testable import LilloCore
@testable import LilloNative
import SwiftUI
import AppKit

struct LibraryStoreTests {
    @Test func meetingTranscriptEditsPersistSeparatelyFromTheSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let edits = LibraryEdits(root: root)
        _ = try await edits.update(meetingID: "meeting-1", transcript: "Corrected transcript text.")
        #expect(try await LibraryEdits(root: root).read(meetingID: "meeting-1").transcript == "Corrected transcript text.")
    }

    @Test func transcriptImportPreservesSourceAcrossTwentyFilesAndRejectsInvalidInput() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NativeMeetings(root: root.appendingPathComponent("meetings"))
        for pass in 0..<20 {
            let url = root.appendingPathComponent("Planning \(pass).\(pass % 2 == 0 ? "txt" : "md")")
            let text = "Speaker One: Café notes \(pass).\n\nSpeaker Two: Keep the exact spacing.\n"
            let data = Data(text.utf8)
            try data.write(to: url)
            let imported = try await store.importTranscript(from: url)
            #expect(imported.title == "Planning \(pass)")
            #expect(imported.status == .complete && imported.transcript == text)
            #expect(try Data(contentsOf: url) == data)
        }
        #expect(try await store.records().count == 20)
        let invalid: [(String, Data)] = [("empty.txt", Data(" \n".utf8)), ("binary.txt", Data([0xff, 0xfe])), ("large.md", Data(repeating: 65, count: 1_000_001)), ("wrong.pdf", Data("Text".utf8))]
        for (name, data) in invalid {
            let url = root.appendingPathComponent(name)
            try data.write(to: url)
            await #expect(throws: (any Error).self) { try await store.importTranscript(from: url) }
            #expect(try Data(contentsOf: url) == data)
        }
        #expect(try await store.records().count == 20)
        let bom = root.appendingPathComponent("BOM.txt")
        try Data("\u{FEFF}Notes".utf8).write(to: bom)
        let imported = try await store.importTranscript(from: bom)
        #expect(imported.transcript == "Notes")
        let edits = try await store.edit(id: imported.id, notes: "My notes", questions: "Next steps?")
        #expect(edits.transcript == "Notes" && edits.notes == "My notes")
    }

    @MainActor @Test func meetingComposerTitlesKeepDefaultsAndBoundUserInput() {
        let date = Date(timeIntervalSince1970: 0)
        #expect(NativeMeetingModel.recordingTitle("  Weekly review  ") == "Weekly review")
        #expect(NativeMeetingModel.recordingTitle(" \n", date: date) == NativeMeetingModel.recordingTitle(nil, date: date))
        #expect(NativeMeetingModel.recordingTitle(String(repeating: "a", count: 300)).count == 240)
    }

    @Test func nativeMeetingDeletionMovesTheCompleteDirectoryToARecoverableLocation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let meetings = root.appendingPathComponent("meetings")
        let recycle = root.appendingPathComponent("recycle")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NativeMeetings(root: meetings)
        let id = UUID()
        let record = NativeMeeting(id: id, directory: meetings.appendingPathComponent(id.uuidString), title: "Delete me")
        try await store.save(record)
        try Data("audio".utf8).write(to: record.directory.appendingPathComponent("microphone.caf"))
        try await store.remove(id: id, recycleRoot: recycle)
        #expect(try await store.records().isEmpty)
        #expect(FileManager.default.fileExists(atPath: recycle.appendingPathComponent(id.uuidString + "/meeting.json").path))
        #expect(FileManager.default.fileExists(atPath: recycle.appendingPathComponent(id.uuidString + "/microphone.caf").path))
    }

    @MainActor @Test func deletingLegacyMeetingHidesItWithoutChangingOriginalDatabase() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("meetings/meeting_minutes.sqlite")
        let original = try Data(contentsOf: database)
        let model = LibraryModel(directory: root)
        await model.refresh(query: "")
        let meeting = try #require(model.meetings.first)
        #expect(await model.delete(meeting))
        await model.refresh(query: "")
        #expect(model.meetings.isEmpty)
        #expect(try await LibraryEdits(root: root.appendingPathComponent("native-library-edits")).read(meetingID: meeting.id).removed == true)
        #expect(try Data(contentsOf: database) == original)
    }
    @MainActor @Test func librarySearchFindsOriginalAndRenamedMeetingsBeyondFirstFiveHundred() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("meetings/meeting_minutes.sqlite")
        try execute(database, """
            WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM numbers WHERE n<600)
            INSERT INTO meetings SELECT 'recent-'||n,'Recent meeting '||n,'2026-10-25','2026-10-25',NULL FROM numbers;
            """)
        let original = try Data(contentsOf: database)
        let model = LibraryModel(directory: root)
        await model.refresh(query: "Earlier meeting")
        #expect(model.meetings.map(\.id) == ["old"])
        try await LibraryEdits(root: root.appendingPathComponent("native-library-edits")).update(meetingID: "old", title: "Renamed archival meeting")
        await model.refresh(query: "Renamed archival")
        #expect(model.meetings.map(\.id) == ["old"])
        #expect(try Data(contentsOf: database) == original)
        await model.refresh(query: "")
        #expect(model.meetings.count == 100 && model.hasMoreMeetings)
        for _ in 0..<6 { await model.loadOlderMeetings(query: "") }
        #expect(model.meetings.count == 601 && !model.hasMoreMeetings)
        #expect(Set(model.meetings.map(\.id)).count == 601)
        await model.refresh(query: "Renamed archival")
        #expect(model.meetings.map(\.id) == ["old"] && !model.hasMoreMeetings)
        let damaged = root.appendingPathComponent("native-library-edits/damaged.json")
        try Data("invalid".utf8).write(to: damaged)
        await model.refresh(query: "Renamed archival")
        #expect(model.meetings.map(\.id) == ["old"] && model.error != nil)
        #expect(try Data(contentsOf: damaged) == Data("invalid".utf8))
        #expect(try Data(contentsOf: database) == original)
    }

    @MainActor @Test func dictationPaginationKeepsOlderItemsReachableWithoutDeletingAnything() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("history.db")
        try execute(database, """
            WITH RECURSIVE numbers(n) AS (SELECT 3 UNION ALL SELECT n+1 FROM numbers WHERE n<222)
            INSERT INTO transcription_history SELECT n,'Older example','words','',100 FROM numbers;
            """)
        let original = try Data(contentsOf: database)
        let model = LibraryModel(directory: root)
        await model.refresh(query: "")
        #expect(model.dictations.count == 100 && model.hasMoreDictations)
        await model.loadOlderDictations()
        #expect(model.dictations.count == 200 && model.hasMoreDictations)
        await model.loadOlderDictations()
        #expect(model.dictations.count == 222 && !model.hasMoreDictations)
        #expect(Set(model.dictations.map(\.id)).count == 222)
        #expect(model.dictations.last?.id == 1)
        #expect(try Data(contentsOf: database) == original)
    }
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"] != nil))
    func fullLibraryRendersSyntheticMeetingsAndDictationsWithoutShowingWindows() async throws {
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try execute(root.appendingPathComponent("history.db"), """
            UPDATE transcription_history SET timestamp=1792591200+id*3600,
              transcription_text=CASE id WHEN 1 THEN 'Can you check the layout on mobile?' ELSE 'The final photos are in the shared folder.' END,post_processed_text='';
            """)
        try execute(root.appendingPathComponent("meetings/meeting_minutes.sqlite"), "UPDATE meetings SET title='Photography Review';")
        let suite = "lillo-library-render-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let appearance = NativeAppearance(defaults: defaults, directory: root)
        // Offscreen windows have no real desktop to composite against. Check
        // the theme's opaque colour here; opacity controls are tested separately.
        appearance.windowOpacity = 100
        let library = LibraryModel(directory: root)
        let meetings = NativeMeetingModel(directory: root)
        let id = UUID()
        var record = NativeMeeting(id: id, directory: root.appendingPathComponent("native-meetings/" + id.uuidString), title: "Homepage Launch Review")
        record.status = .complete
        record.notes = ""
        record.questions = "What should we test next?"
        record.segments = [NativeMeetingSegment(source: "microphone", start: 0, end: 5, text: "Let’s review the next prototype together."), NativeMeetingSegment(source: "system", start: 5, end: 10, text: "I’ll prepare the checklist for tomorrow.")]
        try await NativeMeetings(root: root.appendingPathComponent("native-meetings")).save(record)
        await library.refresh(query: "", nativeMeetings: meetings)
        let dictation = try #require(library.dictations.first)
        _ = try await LibraryEdits(root: root.appendingPathComponent("native-library-edits")).update(meetingID: "native:" + id.uuidString, generatedNotes: "The homepage is ready for Friday’s launch. We agreed to keep the current layout and use the new photography.\n\n## Next Steps\n- Maya will send the final images tonight.\n- Alex will check the mobile layout tomorrow.")
        for dark in [false,true] {
            for selected in [NativePage.meetings, .history] {
                let view = NSHostingView(rootView: WebsiteWorkspace(page: selected, library: library, meetings: meetings, selectedID: id.uuidString)
                    .frame(width: 744, height: 600).environment(\.colorScheme,dark ? .dark : .light))
                view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                view.frame = NSRect(x: 0,y: 0,width: 744,height: 600)
                let window = NSWindow(contentRect: view.frame,styleMask: [.titled],backing: .buffered,defer: true)
                window.isReleasedWhenClosed = false
                window.contentView = view
                defer { window.contentView = nil; window.close() }
                try await Task.sleep(for: .milliseconds(550))
                view.layoutSubtreeIfNeeded()
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let data = try #require(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: output.appendingPathComponent("current-\(selected.rawValue.lowercased())-\(dark ? "dark":"light").png"))
                #expect(!window.isVisible)
            }
        }
        for section in LibrarySection.allCases {
            for dark in [false, true] {
              for embedded in [false, true] {
                let width: CGFloat = embedded ? 488 : 1100
                let height: CGFloat = embedded ? 600 : 800
                appearance.theme = dark ? .dark : .cream
                let view = NSHostingView(rootView: NativeLibraryView(model: library, nativeMeetings: meetings,
                    appearance: appearance, section: section, selectedMeetingID: id.uuidString, selectedDictationID: embedded ? nil : String(dictation.id), embedded: embedded)
                    .frame(width: width, height: height)
                    .background(dark ? Color.black : Color.white))
                view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                view.frame = NSRect(x: 0, y: 0, width: width, height: height)
                let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                window.contentView = view
                defer { window.contentView = nil; window.close() }
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(300))
                view.layoutSubtreeIfNeeded()
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let background = try #require(bitmap.colorAt(x: bitmap.pixelsWide * 9 / 10, y: bitmap.pixelsHigh * 9 / 10)?.usingColorSpace(.sRGB))
                if dark { #expect(background.redComponent < 0.12, "Opaque dark sample: \(background)") }
                else { #expect(background.redComponent > 0.94) }
                let data = try #require(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: output.appendingPathComponent("library-\(embedded ? "embedded" : "split")-\(section.rawValue.lowercased())-\(dark ? "dark" : "light").png"))
                #expect(!window.isVisible)
                #expect(!window.isKeyWindow)
                #expect(data.count > 1000)
              }
            }
        }
    }
    @MainActor @Test func libraryRefreshDiscoversNewNativeMeetingsAcrossTwentyPasses() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LibraryModel(directory: root)
        let meetings = NativeMeetingModel(directory: root)
        let store = NativeMeetings(root: root.appendingPathComponent("native-meetings"))
        for pass in 1...20 {
            let id = UUID()
            var record = NativeMeeting(id: id, directory: root.appendingPathComponent("native-meetings/" + id.uuidString), title: "New meeting \(pass)")
            record.status = .complete
            record.segments = [NativeMeetingSegment(source: "microphone", start: 0, end: 1, text: "Synthetic completed meeting \(pass)")]
            try await store.save(record)
            await library.refresh(query: "", nativeMeetings: meetings)
            #expect(meetings.records.count == pass)
            #expect(meetings.records.contains { $0.id == id && $0.transcript.contains("Synthetic completed meeting \(pass)") })
            #expect(library.meetings.count == 1)
        }
        // A broken legacy database must not hide newly recovered native audio.
        try Data("damaged fixture".utf8).write(to: root.appendingPathComponent("meetings/meeting_minutes.sqlite"))
        let recoveredID = UUID()
        let directory = root.appendingPathComponent("native-meetings/" + recoveredID.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let audio = Data([0, 1, 2, 3])
        try audio.write(to: directory.appendingPathComponent("microphone.caf"))
        await library.refresh(query: "", nativeMeetings: meetings)
        #expect(library.error != nil)
        #expect(meetings.records.count == 21)
        #expect(meetings.records.first(where: { $0.id == recoveredID })?.status == .interrupted)
        #expect(try Data(contentsOf: directory.appendingPathComponent("microphone.caf")) == audio)
    }
    @MainActor @Test func originalNotesCancelRetryAndConcurrentEditsRemainReliableForTwentyRuns() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryModel(directory: root)
        await model.refresh(query: "")
        let meeting = try #require(model.meetings.first)
        for pass in 1...20 {
            await model.generateNotes(meeting, using: LocalNotes(generate: { _ in
                await model.cancelNotes()
                return "Cancelled output must not be saved"
            }))
            #expect(model.generatingNotesID == nil)
            #expect(model.edits[meeting.id]?.generatedNotes != "Cancelled output must not be saved")
            await model.generateNotes(meeting, using: LocalNotes(generate: { _ in
                await model.edit(meeting.id, notes: "Edited while generating \(pass)")
                return "Generated draft \(pass)"
            }))
            #expect(model.edits[meeting.id]?.notes == "Edited while generating \(pass)")
            #expect(model.edits[meeting.id]?.generatedNotes == "Generated draft \(pass)")
            #expect(model.generatingNotesID == nil)
            #expect(model.error == nil)
        }
    }

    @MainActor @Test func originalMeetingNotesGenerationPreservesPersonalEditsAndSurvivesReopen() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryModel(directory: root)
        await model.refresh(query: "")
        let meeting = try #require(model.meetings.first)
        await model.edit(meeting.id, notes: "My personal notes")
        await model.generateNotes(meeting, using: LocalNotes(generate: { transcript in
            #expect(transcript.contains("First sentence."))
            return "## Summary\nA synthetic meeting."
        }))
        let reopened = LibraryModel(directory: root)
        await reopened.refresh(query: "")
        #expect(reopened.edits[meeting.id]?.notes == "My personal notes")
        #expect(reopened.edits[meeting.id]?.generatedNotes == "## Summary\nA synthetic meeting.")
        #expect(model.generatingNotesID == nil)
        #expect(model.error == nil)
    }

    @MainActor @Test func damagedEditFileCannotHideOriginalMeetingOrBeSilentlyOverwritten() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let editRoot = root.appendingPathComponent("native-library-edits")
        let edits = LibraryEdits(root: editRoot)
        try await edits.update(meetingID: "old", notes: "Saved native notes")
        let path = try #require(FileManager.default.contentsOfDirectory(at: editRoot, includingPropertiesForKeys: nil).first)
        let damaged = Data("interrupted metadata".utf8)
        try damaged.write(to: path)
        let model = LibraryModel(directory: root)
        await model.refresh(query: "")
        #expect(model.meetings.count == 1)
        #expect(model.error != nil)
        await model.edit("old", title: "Must not erase damaged file")
        #expect(model.error != nil)
        #expect(try Data(contentsOf: path) == damaged)
    }

    @MainActor @Test func canvasEditorHasNoGuttersAndEditsItsBindingWithoutAWindow() throws {
        var text = "Original note"
        let view = NSHostingView(rootView: NativeCanvasEditor(text: Binding(get: { text }, set: { text = $0 })).frame(width: 300, height: 120))
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 120)
        view.layoutSubtreeIfNeeded()
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews { if let found = findScroll(child) { return found } }
            return nil
        }
        let scroll = try #require(findScroll(view))
        let editor = try #require(scroll.documentView as? NSTextView)
        #expect(!scroll.hasVerticalScroller)
        #expect(!scroll.hasHorizontalScroller)
        #expect(scroll.borderType == .noBorder)
        #expect(editor.string == "Original note")
        editor.insertText("Revised note", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        #expect(text == "Revised note")
        #expect(view.window == nil)
    }

    @MainActor @Test func nativeLibraryLoadsAndEditsExistingMeetingsAcrossRepeatedRefreshes() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryModel(directory: root)
        await model.refresh(query: "")
        let meeting = try #require(model.meetings.first)
        await model.select(meeting)
        #expect(model.loadedMeetingID == "old")
        #expect(model.transcript.contains("First sentence."))
        for pass in 1...20 {
            await model.edit(meeting.id, title: "Edited meeting \(pass)", notes: "Notes \(pass)")
            await model.refresh(query: "Edited meeting \(pass)")
            #expect(model.meetings.count == 1)
            #expect(model.title(meeting) == "Edited meeting \(pass)")
            #expect(model.edits[meeting.id]?.notes == "Notes \(pass)")
            #expect(model.error == nil)
        }
        let reopened = LibraryModel(directory: root)
        await reopened.refresh(query: "Edited meeting 20")
        #expect(reopened.title(meeting) == "Edited meeting 20")
    }

    @MainActor @Test func originalMeetingDetailRendersOffscreenWithSyntheticContent() async throws {
        guard let output = ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"] else { return }
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryModel(directory: root)
        await model.refresh(query: "")
        let meeting = try #require(model.meetings.first)
        await model.select(meeting)
        await model.edit(meeting.id, title: "Product planning", notes: "Confirm the launch checklist and review the next prototype.", questions: "What should we test next?")
        let view = NSHostingView(rootView: OriginalMeetingDetail(record: meeting, model: model)
            .padding(28).frame(width: 720, height: 740, alignment: .topLeading)
            .background(Color.white).environment(\.colorScheme, .light))
        view.appearance = NSAppearance(named: .aqua)
        view.frame = NSRect(x: 0, y: 0, width: 720, height: 740)
        view.layoutSubtreeIfNeeded()
        // No window is created or ordered onscreen; all content is synthetic.
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        let directory = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("original-meeting-light.png")
        try data.write(to: path)
        print("Offscreen synthetic native meeting snapshot: \(path.path)")
        #expect(data.count > 1000)
    }

    @Test func existingMeetingEditsPersistSeparatelyAndPreserveOriginalDatabase() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("meetings/meeting_minutes.sqlite")
        try execute(database, "CREATE TABLE meeting_notes(meeting_id TEXT PRIMARY KEY,notes_markdown TEXT); INSERT INTO meeting_notes VALUES('old','Original notes');")
        let original = try Data(contentsOf: database)
        let library = LibraryStore(directory: root)
        #expect(try await library.notes(meetingID: "old") == "Original notes")
        let edits = LibraryEdits(root: root.appendingPathComponent("native-library-edits"))
        try await edits.update(meetingID: "old", title: "Edited title")
        try await edits.update(meetingID: "old", notes: "Edited notes")
        try await edits.update(meetingID: "old", questions: "Next steps?")
        let reloaded = try await LibraryEdits(root: root.appendingPathComponent("native-library-edits")).read(meetingID: "old")
        #expect(reloaded.title == "Edited title")
        #expect(reloaded.notes == "Edited notes")
        #expect(reloaded.questions == "Next steps?")
        try await edits.update(meetingID: "old", notes: "")
        #expect(try await edits.read(meetingID: "old").notes == "")
        #expect(try await library.meetings().first?.title == "Earlier meeting")
        #expect(try await library.notes(meetingID: "old") == "Original notes")
        #expect(try Data(contentsOf: database) == original)
        try execute(database, "CREATE TABLE lillo_workspace(meeting_id TEXT PRIMARY KEY,user_notes TEXT,enhanced_notes TEXT); INSERT INTO lillo_workspace VALUES('old','Personal notes','Generated notes');")
        let workspaceBytes = try Data(contentsOf: database)
        #expect(try await library.notes(meetingID: "old") == "## My notes\n\nPersonal notes\n\n## Meeting notes\n\nGenerated notes")
        #expect(try Data(contentsOf: database) == workspaceBytes)
        try await edits.update(meetingID: "../../outside", title: "Contained")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("outside.json").path))
        #expect(try await edits.read(meetingID: "../../outside").title == "Contained")
    }

    @Test func copyLastRecoversOriginalAndNewNativeTextWithoutEmptyRecordsHidingIt() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let recovery = LastTranscriptStore(directory: root)
        #expect(await recovery.dictation() == "Keep these words.")
        #expect(await recovery.meeting() == "Alex\nFirst sentence. Second sentence.\n\nJamie\nHello.")
        let history = NativeHistory(root: root.appendingPathComponent("native-recordings"))
        try await history.save(NativeHistoryRecord(id: UUID(), created: Date(timeIntervalSince1970: 200), audio: root.appendingPathComponent("synthetic.caf"), raw: "Recovered native words", text: "", completed: false))
        try await history.save(NativeHistoryRecord(id: UUID(), created: Date(timeIntervalSince1970: 300), audio: root.appendingPathComponent("empty.caf"), raw: "", text: "", completed: false))
        #expect(await recovery.dictation() == "Recovered native words")
        let id = UUID()
        let meetings = NativeMeetings(root: root.appendingPathComponent("native-meetings"))
        var meeting = NativeMeeting(id: id, directory: root.appendingPathComponent("native-meetings/" + id.uuidString), title: "Latest", created: Date(timeIntervalSince1970: 1_800_000_000))
        meeting.segments = [NativeMeetingSegment(source: "microphone", start: 0, end: 1, text: "Native meeting words")]
        try await meetings.save(meeting)
        #expect(await recovery.meeting() == "Microphone\nNative meeting words")
    }

    @Test func copyLastSkipsHundredsOfEmptyOriginalRows() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let meetingDB = root.appendingPathComponent("meetings/meeting_minutes.sqlite")
        let historyDB = root.appendingPathComponent("history.db")
        for index in 0..<150 {
            try execute(meetingDB, "INSERT INTO meetings VALUES('blank-\(index)','Empty','2026-10-23','2026-10-23',NULL)")
            try execute(historyDB, "INSERT INTO transcription_history VALUES(\(1000 + index),'Empty','','',\(1000 + index))")
        }
        let before = try [meetingDB, historyDB].map { try Data(contentsOf: $0) }
        let recovery = LastTranscriptStore(directory: root)
        #expect(await recovery.dictation() == "Keep these words.")
        #expect(await recovery.meeting() == "Alex\nFirst sentence. Second sentence.\n\nJamie\nHello.")
        #expect(try [meetingDB, historyDB].map { try Data(contentsOf: $0) } == before)
    }

    @Test func closedWALLibraryCanBeReadWithoutAWriter() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("meetings/meeting_minutes.sqlite")
        try execute(database, "PRAGMA journal_mode=WAL; UPDATE meetings SET title='Closed WAL meeting'; PRAGMA wal_checkpoint(TRUNCATE)")
        // The connection is closed and checkpointed. Remove only this test's
        // disposable empty sidecars to reproduce a library with no active writer.
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: database.path + suffix)
            if FileManager.default.fileExists(atPath: sidecar.path) {
                try FileManager.default.removeItem(at: sidecar)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: database.path + "-wal"))
        let before = try Data(contentsOf: database)
        let rows = try await LibraryStore(directory: root).meetings()
        #expect(rows.first?.title == "Closed WAL meeting")
        #expect(try Data(contentsOf: database) == before)
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lillo-native-tests-\(UUID())")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("meetings"), withIntermediateDirectories: true)
        try execute(root.appendingPathComponent("meetings/meeting_minutes.sqlite"), """
            CREATE TABLE meetings(id TEXT PRIMARY KEY,title TEXT,created_at TEXT,updated_at TEXT,folder_path TEXT);
            CREATE TABLE transcripts(id TEXT PRIMARY KEY,meeting_id TEXT,transcript TEXT,speaker TEXT,audio_start_time REAL,timestamp TEXT);
            INSERT INTO meetings VALUES('old','Earlier meeting','2026-10-20','2026-10-20',NULL);
            INSERT INTO transcripts VALUES('b','old','Second sentence.','Alex',2,'2026-10-20');
            INSERT INTO transcripts VALUES('a','old','First sentence.','Alex',0,'2026-10-20');
            INSERT INTO transcripts VALUES('c','old','Hello.','Jamie',4,'2026-10-20');
            """
        )
        try execute(root.appendingPathComponent("history.db"), """
            CREATE TABLE transcription_history(id INTEGER PRIMARY KEY,title TEXT,transcription_text TEXT,post_processed_text TEXT,timestamp INTEGER);
            INSERT INTO transcription_history VALUES(1,'First','Original first.','Polished first.',100);
            INSERT INTO transcription_history VALUES(2,'Second','Keep these words.','  ',100);
            """
        )
        return root
    }

    private func execute(_ path: URL, _ sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(path.path, &db) == SQLITE_OK, let db else {
            throw LibraryFailure.database("Fixture could not open")
        }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw LibraryFailure.database(String(cString: sqlite3_errmsg(db)))
        }
    }

    @Test func freshReadFindsMeetingSavedBetweenRefreshes() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(directory: root)
        let before = try await store.meetings()
        #expect(before.map(\.id) == ["old"])
        try execute(root.appendingPathComponent("meetings/meeting_minutes.sqlite"),
                    "INSERT INTO meetings VALUES('new','Just recorded','2026-10-22','2026-10-22',NULL)")
        let after = try await store.meetings()
        #expect(after.map(\.id) == ["new", "old"])
    }

    @Test func readsLeaveBothDatabasesByteIdentical() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = [root.appendingPathComponent("history.db"), root.appendingPathComponent("meetings/meeting_minutes.sqlite")]
        let before = try paths.map { try Data(contentsOf: $0) }
        let store = LibraryStore(directory: root)
        _ = try await store.meetings()
        _ = try await store.transcript(meetingID: "old")
        _ = try await store.dictations()
        #expect(try paths.map { try Data(contentsOf: $0) } == before)
    }

    @Test func transcriptIsOrderedAndGroupedBySpeaker() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("meetings/meeting_minutes.sqlite")
        let before = try Data(contentsOf: database)
        let store = LibraryStore(directory: root)
        let text = try await store.transcript(meetingID: "old")
        #expect(text == "Alex\nFirst sentence. Second sentence.\n\nJamie\nHello.")
        _ = try await LibraryEdits(root: root.appendingPathComponent("native-library-edits"))
            .update(meetingID: "old", transcript: "Corrected inline transcript.")
        #expect(try await store.transcript(meetingID: "old") == "Corrected inline transcript.")
        #expect(try Data(contentsOf: database) == before)
    }

    @Test func searchTreatsInputAsLiteralAndCanFindTranscript() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(directory: root)
        let matches = try await store.meetings(query: "second sentence")
        #expect(matches.count == 1)
        let injection = try await store.meetings(query: "' OR 1=1 --")
        #expect(injection.isEmpty)
        let all = try await store.meetings(limit: 0)
        #expect(all.count == 1)
    }

    @Test func historyKeepsRawTextWhenCleanupIsEmptyAndUsesIDTieBreak() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let rows = try await LibraryStore(directory: root).dictations()
        #expect(rows.map(\.id) == [2, 1])
        #expect(rows.map(\.text) == ["Keep these words.", "Polished first."])
    }

    @Test func missingDatabaseIsNeverCreated() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lillo-missing-\(UUID())")
        do {
            _ = try await LibraryStore(directory: root).meetings()
            Issue.record("Missing store must fail without creating data")
        } catch { #expect(!FileManager.default.fileExists(atPath: root.path)) }
    }
}

struct DictationSessionTests {
    @Test func emptyRecognitionFinishesWithoutAnInsertion() {
        var session = DictationSession()
        let token = session.begin()!
        session.recognized("  \n", for: token)
        #expect(session.phase == .idle)
        #expect(session.polished("Late text", for: token) == nil)
        #expect(session.begin() != nil)
    }

    @Test func twentyRepeatedCancelAndSkipCyclesNeverLeakOldOutput() {
        var session = DictationSession()
        for _ in 0..<20 {
            let old = session.begin()!
            session.recognized("Cancelled words", for: old)
            session.cancel()
            let current = session.begin()!
            #expect(session.polished("Late old output", for: old) == nil)
            #expect(session.phase == .listening)
            session.recognized("Keep every current word", for: current)
            #expect(session.skipPolishing(for: current) == "Keep every current word")
            #expect(session.polished("Late duplicate", for: current) == nil)
            session.insertionFinished(for: current)
            #expect(session.phase == .idle)
            #expect(session.recoverableText == "Keep every current word")
        }
    }

    @Test func noReadyStateAndSingleInsertionTransition() {
        var session = DictationSession()
        let token = session.begin()!
        #expect(session.begin() == nil)
        session.recognized("raw", for: token)
        #expect(session.polished("Clean.", for: token) == "Clean.")
        #expect(session.phase == .pasting)
        #expect(session.skipPolishing(for: token) == nil)
        session.insertionFinished(for: token)
        #expect(session.phase == .idle)
        #expect(session.recoverableText == "Clean.")
    }

    @Test func wordCountBudgetMatchesProduction() {
        for count in [0, 1, 5] { #expect(DictationSession.polishingBudget(wordCount: count) == .seconds(1)) }
        for count in [6, 10] { #expect(DictationSession.polishingBudget(wordCount: count) == .seconds(2)) }
        for count in [11, 28] { #expect(DictationSession.polishingBudget(wordCount: count) == .seconds(4)) }
        #expect(DictationSession.polishingBudget(wordCount: 60) == .milliseconds(6200))
        #expect(DictationSession.polishingBudget(wordCount: 1000) == .seconds(8))
    }
}

private struct WebsiteWorkspace: View {
    var page: NativePage
    var library: LibraryModel
    var meetings: NativeMeetingModel
    var selectedID: String
    @Environment(\.colorScheme) var scheme
    var body: some View {
        HStack(spacing: 0) {
            NativeSidebar(page: .constant(page))
            NativeLibraryView(model: library,nativeMeetings: meetings, section: page == .meetings ? .meetings : .dictations, selectedMeetingID: page == .meetings ? selectedID : nil, embedded: true)
        }.font(NativeTypography.body()).foregroundStyle(NativePalette.text(scheme)).background(NativePalette.background(scheme))
    }
}
