import Foundation
import Testing
import CSQLite
@testable import LilloCore
@testable import LilloNative

struct WritingPreferencesTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_PREFERENCE_BENCHMARK"] == "1"))
    func measurePreferenceOverlapWithSyntheticRecognition() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lillo-preference-bench-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WritingPreferencesStore(directory: root)
        var fixture = WritingPreferences()
        fixture.polishingPrompts = [.standard]
        fixture.customWords = (0..<20).map { "spoken word \($0)=>Written\($0)" }
        try await store.save(fixture)
        let clock = ContinuousClock()
        func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }
        var reads: [Double] = [], serial: [Double] = [], parallel: [Double] = []
        for _ in 0..<30 {
            var start = clock.now
            #expect(try await store.load() == fixture)
            reads.append(milliseconds(start.duration(to: clock.now)))
            start = clock.now
            try await Task.sleep(for: .milliseconds(20))
            #expect(try await store.load() == fixture)
            serial.append(milliseconds(start.duration(to: clock.now)))
            start = clock.now
            async let preferences = store.load()
            try await Task.sleep(for: .milliseconds(20))
            #expect(try await preferences == fixture)
            parallel.append(milliseconds(start.duration(to: clock.now)))
        }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        print("PREFERENCE_BENCHMARK runs=30 settings_median_ms=\(median(reads)) settings_max_ms=\(reads.max()!) serial_median_ms=\(median(serial)) parallel_median_ms=\(median(parallel)) simulated_recognition_ms=20")
    }
    @Test func appConflictExcludesSelfButBlocksAnotherRecordingProcess() {
        #expect(!NativeAppConflict.containsOtherProcess([], currentPID: 42))
        #expect(!NativeAppConflict.containsOtherProcess([42, 42], currentPID: 42))
        #expect(NativeAppConflict.containsOtherProcess([43], currentPID: 42))
        #expect(NativeAppConflict.containsOtherProcess([42, 43], currentPID: 42))
    }

    @MainActor @Test func writingSettingsSurviveTwentySaveReopenCyclesAndPreserveDamagedOverrides() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = NativeWritingSettingsModel(directory: root)
        await model.load()
        for pass in 1...20 {
            var value = model.preferences
            value.customWords = ["Test spelling \(pass)"]
            value.polishingEnabled = pass % 2 == 0
            await model.save(value)
            let reopened = NativeWritingSettingsModel(directory: root)
            await reopened.load()
            #expect(reopened.preferences == value)
            #expect(reopened.error == nil)
            #expect(model.savedPreferences == value)
        }
        let file = root.appendingPathComponent("native-preferences/writing.json")
        let damaged = Data("interrupted preferences".utf8)
        try damaged.write(to: file)
        let reopened = NativeWritingSettingsModel(directory: root)
        await reopened.load()
        #expect(!reopened.loaded)
        await reopened.save(WritingPreferences())
        #expect(reopened.error != nil)
        #expect(try Data(contentsOf: file) == damaged)
    }

    @Test func dictionaryPreservesUnicodePunctuationParagraphsAndRecordedMappings() {
        #expect(DictionaryCorrection.apply("“alex morgan,”\n\nOpen AI", words: ["alex morgan=>Alex Morgan", "OpenAI"], threshold: 0.18) == "“Alex Morgan,”\n\nOpenAI")
        #expect(DictionaryCorrection.apply("CHARGE B is great", words: ["ChargeBee"], threshold: 0.5) == "CHARGEBEE is great")
        #expect(DictionaryCorrection.apply("use GPT4 for this", words: ["GPT-4"], threshold: 0.5) == "use GPT-4 for this")
        #expect(DictionaryCorrection.apply("alex morgan", words: ["alex morgan=>Alex Morgan"], threshold: 0) == "Alex Morgan")
        #expect(DictionaryCorrection.apply("leave\n\n  this unchanged", words: [], threshold: 0.18) == "leave\n\n  this unchanged")
    }

    @Test func preferencesReadOriginalDataAndSaveNativeOverridesWithoutChangingSources() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("meetings"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = root.appendingPathComponent("settings_store.json")
        let data = try JSONSerialization.data(withJSONObject: ["settings": ["custom_words": ["alex morgan=>Alex Morgan"], "word_correction_threshold": 0.18, "post_process_enabled": false]])
        try data.write(to: settings)
        let database = root.appendingPathComponent("meetings/meeting_minutes.sqlite")
        var db: OpaquePointer?
        #expect(sqlite3_open(database.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "CREATE TABLE lillo_snippets(trigger TEXT, expansion TEXT); INSERT INTO lillo_snippets VALUES('my link','https://example.test'); CREATE TABLE lillo_styles(app_id TEXT,style TEXT); INSERT INTO lillo_styles VALUES('com.example.editor','formal');", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let databaseBytes = try Data(contentsOf: database)
        let store = WritingPreferencesStore(directory: root)
        var saved = try await store.load()
        #expect(saved.customWords == ["alex morgan=>Alex Morgan"])
        #expect(!saved.polishingEnabled)
        saved.customWords.append("Lillo")
        try await store.save(saved)
        #expect(try await WritingPreferencesStore(directory: root).load() == saved)
        #expect(try Data(contentsOf: database) == databaseBytes)
        #expect(try Data(contentsOf: settings) == data)
    }

    @Test func customSpellingsAndPolishingSwitchArePreserved() {
        var preferences = WritingPreferences()
        preferences.customWords = ["alex morgan=>Alex Morgan", "OpenAI", "GPT"]
        #expect(preferences.prepare("send this to alex morgan today").text == "send this to Alex Morgan today")
        #expect(preferences.prepare("Open AI GPT model").text == "OpenAI GPT model")
        #expect(!preferences.prepare("alex morgan").bypassPolishing)
        preferences.polishingEnabled = false
        #expect(preferences.prepare("alex morgan").bypassPolishing)
    }
}

struct PolishingPromptParityTests {
    @Test func oldNativeDocumentsRemainReadable() throws {
        let data = Data(#"{"customWords":[],"correctionThreshold":0.18,"snippets":{"hello":"expansion"},"styles":{"editor":"verbatim"},"polishingEnabled":true}"#.utf8)
        let value = try JSONDecoder().decode(WritingPreferences.self, from: data)
        #expect(value.selectedPolishingPrompt == .standard)
        #expect(value.prepare("hello").text == "hello")
        #expect(!value.prepare("hello").bypassPolishing)
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any]
        #expect((saved?["snippets"] as? [String: String])?["hello"] == "expansion")
        #expect((saved?["styles"] as? [String: String])?["editor"] == "verbatim")
    }
    @Test func originalPromptsImportAndTwentyEditsPersistWithoutChangingOriginal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("settings_store.json")
        let data = Data(#"{"settings":{"post_process_prompts":[{"id":"old","name":"My prompt","prompt":"Keep the words. ${output}"}],"post_process_selected_prompt_id":"old"}}"#.utf8)
        try data.write(to: original)
        let store = WritingPreferencesStore(directory: root)
        // Simulate a native settings file saved before prompt support existed.
        try await store.save(WritingPreferences())
        var value = try await store.load()
        #expect(value.selectedPolishingPrompt?.name == "My prompt")
        for index in 0..<20 {
            let previous = value
            let prompt = PolishingPrompt(name: "Prompt \(index)", prompt: "Use paragraphs \(index)")
            value.polishingPrompts = [prompt]; value.selectedPolishingPromptID = prompt.id
            try await store.save(value, expected: previous)
            #expect(try await store.load() == value)
        }
        #expect(try Data(contentsOf: original) == data)
        value.polishingPrompts = []; value.selectedPolishingPromptID = nil
        try await store.save(value)
        #expect(try await store.load().selectedPolishingPrompt == nil)
    }
}
