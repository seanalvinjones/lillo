import Foundation
import Testing
@testable import LilloCore
@testable import LilloNative

struct HistoryRetentionTests {
    @Test func keepLatestPlansAcrossNativeAndLegacyHistoryWithoutCountingSavedItems() {
        let items = [
            HistoryRetentionItem(id: "native:newest", created: Date(timeIntervalSince1970: 100), saved: false),
            HistoryRetentionItem(id: "legacy:2", created: Date(timeIntervalSince1970: 90), saved: false),
            HistoryRetentionItem(id: "native:saved", created: Date(timeIntervalSince1970: 80), saved: true),
            HistoryRetentionItem(id: "native:older", created: Date(timeIntervalSince1970: 70), saved: false),
            HistoryRetentionItem(id: "legacy:1", created: Date(timeIntervalSince1970: 60), saved: false),
        ]
        #expect(HistoryRetentionPeriod.preserveLimit.removalIDs(items, limit: 2, now: Date(timeIntervalSince1970: 200)) == ["native:older", "legacy:1"])
        #expect(HistoryRetentionPeriod.never.removalIDs(items, limit: 0, now: Date(timeIntervalSince1970: 200)).isEmpty)
    }

    @Test func explicitCleanupRecyclesSelectedCompletedAndInterruptedNativeFolders() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("native-recordings")
        let store = NativeHistory(root: root)
        var records: [NativeHistoryRecord] = []
        for index in 0..<3 {
            let id = UUID(), audio = root.appendingPathComponent(id.uuidString + "/audio.caf")
            let record = NativeHistoryRecord(id: id, created: Date(timeIntervalSince1970: Double(index)), audio: audio,
                                             raw: "raw", text: index == 1 ? "" : "text", completed: index != 1)
            try await store.save(record)
            try Data([1, 2, 3]).write(to: audio)
            records.append(record)
        }
        let recycled = base.appendingPathComponent("test-trash")
        try FileManager.default.createDirectory(at: recycled, withIntermediateDirectories: true)
        let count = try await store.recycle(ids: [records[0].id, records[1].id]) { url in
            try FileManager.default.moveItem(at: url, to: recycled.appendingPathComponent(url.lastPathComponent))
        }
        #expect(count == 2)
        #expect(try await store.records().map(\.id) == [records[2].id])
        #expect(Set(try FileManager.default.contentsOfDirectory(at: recycled, includingPropertiesForKeys: nil).map(\.lastPathComponent)) == Set([records[0].id.uuidString, records[1].id.uuidString]))
    }

    @Test func twentyCleanupRunsPreserveSavedPendingAndLegacyFiles() async throws {
        for _ in 0..<20 {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: base) }
            let root = base.appendingPathComponent("native-recordings")
            let store = NativeHistory(root: root)
            let now = Date(timeIntervalSince1970: 1_000_000)
            var records: [NativeHistoryRecord] = []
            for i in 0..<9 {
                let id = UUID(), audio = root.appendingPathComponent(id.uuidString + "/audio.caf")
                let record = NativeHistoryRecord(id: id, created: now.addingTimeInterval(-Double(i + 1) * 86400), audio: audio, raw: "raw", text: "text", completed: i != 8)
                try await store.save(record)
                try Data([1, 2, 3]).write(to: audio)
                records.append(record)
            }
            let saved = records[0]
            _ = try await HistoryEdits(directory: base).update(id: "native:" + saved.id.uuidString, favourite: true)
            let legacy = base.appendingPathComponent("history.db")
            try Data("untouched".utf8).write(to: legacy)
            let recycled = base.appendingPathComponent("test-trash")
            try FileManager.default.createDirectory(at: recycled, withIntermediateDirectories: true)
            let count = try await store.recycleExpired(period: .preserveLimit, limit: 2, now: now) { url in
                try FileManager.default.moveItem(at: url, to: recycled.appendingPathComponent(url.lastPathComponent))
            }
            #expect(count == 5)
            let remaining = try await store.records()
            #expect(Set(remaining.map(\.id)) == Set([records[0].id, records[1].id, records[2].id, records[8].id]))
            #expect(try Data(contentsOf: legacy) == Data("untouched".utf8))
            #expect(try FileManager.default.contentsOfDirectory(at: recycled, includingPropertiesForKeys: nil).count == 5)
        }
    }
    @Test func neverAgeBoundariesAndSavedExemption() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        let record = NativeHistoryRecord(id: UUID(), created: now.addingTimeInterval(-3 * 86400), audio: URL(fileURLWithPath: "/unused"), raw: "", text: "text", completed: true)
        #expect(HistoryRetentionPeriod.never.candidates([record], saved: [], limit: 0, now: now).isEmpty)
        #expect(HistoryRetentionPeriod.days3.candidates([record], saved: [], limit: 0, now: now).isEmpty)
        #expect(HistoryRetentionPeriod.days3.candidates([record], saved: [], limit: 0, now: now.addingTimeInterval(1)).count == 1)
        #expect(HistoryRetentionPeriod.preserveLimit.candidates([record], saved: [record.id], limit: 0, now: now).isEmpty)
        #expect(HistoryRetentionPeriod.weeks2.age == TimeInterval(14 * 86400))
        #expect(HistoryRetentionPeriod.months3.age == TimeInterval(90 * 86400))
    }
    @Test func damagedPreferencesAndOutsideAudioFailClosed() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("native-recordings"), store = NativeHistory(root: base.appendingPathComponent("native-recordings"))
        let record = NativeHistoryRecord(id: UUID(), created: .distantPast, audio: base.appendingPathComponent("outside.caf"), raw: "", text: "text", completed: true)
        try await store.save(record)
        #expect(try await store.recycleExpired(period: .preserveLimit, limit: 0) { _ in Issue.record("Outside audio reached recycler") } == 0)
        #expect(try await store.records().first?.audio.path.hasPrefix(root.path) == true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("native-preferences"), withIntermediateDirectories: true)
        try Data("invalid".utf8).write(to: base.appendingPathComponent("native-preferences/history-edits.json"))
        await #expect(throws: (any Error).self) { try await store.recycleExpired(period: .days3, limit: 0) { _ in Issue.record("Damaged preferences reached recycler") } }
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(record.id.uuidString + "/record.json").path))
    }
    @MainActor @Test func defaultsNeverCleanAndExplicitChoicesPersist() throws {
        let name = "retention-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let legacy = Data(#"{"settings":{"history_limit":8,"recording_retention_period":"days3"}}"#.utf8)
        let settings = NativeHistoryRetentionSettings(defaults: defaults, legacy: legacy)
        #expect(settings.period == .never && settings.limit == 8)
        for policy in HistoryRetentionPeriod.allCases {
            settings.period = policy; settings.limit = 12
            let reopened = NativeHistoryRetentionSettings(defaults: defaults)
            #expect(reopened.period == policy && reopened.limit == 12)
        }
        settings.limit = -1
        #expect(NativeHistoryRetentionSettings(defaults: defaults).limit == 0)
    }
}
