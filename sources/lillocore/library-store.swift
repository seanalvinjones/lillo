import Foundation
import CSQLite

public struct MeetingRecord: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let createdAt: String
    public let updatedAt: String
    public let folder: String?
    public let segmentCount: Int
}

public struct DictationRecord: Identifiable, Sendable, Hashable {
    public let id: Int64
    public let title: String
    public let text: String
    public let timestamp: TimeInterval
}

public struct MeetingSearchResult: Sendable {
    public let id: String
    public let title: String
    public let createdAt: String
    public let excerpt: String
    static func preview(_ text: String, query: String) -> String {
        let match = query.isEmpty ? nil : text.range(of: query, options: .caseInsensitive)
        let start = match.flatMap { text.index($0.lowerBound, offsetBy: -70, limitedBy: text.startIndex) } ?? text.startIndex
        let end = text.index(start, offsetBy: 280, limitedBy: text.endIndex) ?? text.endIndex
        return (start == text.startIndex ? "" : "…") + text[start..<end] + (end == text.endIndex ? "" : "…")
    }
}

private final class SearchTitles {
    let values: [String: String]
    init(_ values: [String: String]) { self.values = values }
}

public enum LibraryFailure: Error, LocalizedError, Sendable {
    case database(String)
    public var errorDescription: String? {
        switch self { case .database(let message): return message }
    }
}

/// Read-only access is intentionally the entire interface during migration.
/// Each request reads current SQLite state; a missed UI event cannot freeze a cache.
public actor LibraryStore {
    public let directory: URL

    public static var sqliteVersion: String { String(cString: sqlite3_libversion()) }

    public static var productionDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ca.theliminals.lillo.portfolio", isDirectory: true)
    }

    public init(directory: URL = LibraryStore.productionDirectory) {
        self.directory = directory
    }

    public func meetings(query: String = "", limit: Int = 100, offset: Int = 0, titles: [String: String] = [:]) throws -> [MeetingRecord] {
        try database("meetings/meeting_minutes.sqlite") { db in
            try registerSearchFunctions(db, titles: titles)
            let sql = """
                SELECT m.id,m.title,m.created_at,m.updated_at,m.folder_path,COUNT(t.id)
                FROM meetings m LEFT JOIN transcripts t ON t.meeting_id=m.id
                WHERE lillo_match(lillo_title(m.id,m.title),?1) OR EXISTS(
                    SELECT 1 FROM transcripts s WHERE s.meeting_id=m.id
                    AND lillo_match(s.transcript,?1))
                GROUP BY m.id ORDER BY julianday(m.created_at) DESC,m.id DESC LIMIT ?2 OFFSET ?3
                """
            return try rows(db, sql: sql, text: query, limit: limit, offset: offset) { statement in
                MeetingRecord(id: string(statement, 0), title: string(statement, 1),
                              createdAt: string(statement, 2),
                              updatedAt: string(statement, 3),
                              folder: sqlite3_column_type(statement, 4) == SQLITE_NULL ? nil : string(statement, 4),
                              segmentCount: Int(sqlite3_column_int64(statement, 5)))
            }
        }
    }

    public func transcript(meetingID: String) throws -> String {
        let edit = try LibraryEdits.read(root: directory.appendingPathComponent("native-library-edits"), meetingID: meetingID)
        if let transcript = edit.transcript { return transcript }
        let names = edit.speakerNames ?? [:]
        return try database("meetings/meeting_minutes.sqlite") { db in
            let segments: [(String, String)] = try rows(db, sql: """
                SELECT transcript,COALESCE(speaker,'') FROM transcripts WHERE meeting_id=?1
                ORDER BY COALESCE(audio_start_time,0),timestamp,id
                """, text: meetingID) { (string($0, 0), string($0, 1)) }
            var blocks: [String] = []
            var previousSpeaker: String?
            for (text, originalSpeaker) in segments where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let speaker = names[originalSpeaker] ?? originalSpeaker
                if previousSpeaker == speaker, !blocks.isEmpty {
                    blocks[blocks.count - 1] += " " + text
                } else {
                    blocks.append(speaker.isEmpty ? text : "\(speaker)\n\(text)")
                }
                previousSpeaker = speaker
            }
            return blocks.joined(separator: "\n\n")
        }
    }

    public func speakers(meetingID: String) throws -> [String] {
        try database("meetings/meeting_minutes.sqlite") { db in
            try rows(db, sql: "SELECT DISTINCT COALESCE(speaker,'') FROM transcripts WHERE meeting_id=?1", text: meetingID) { string($0, 0) }
        }
    }

    public func containsMeeting(id: String) throws -> Bool {
        try database("meetings/meeting_minutes.sqlite") { db in
            let matches: [String] = try rows(db, sql: "SELECT id FROM meetings WHERE id=?1 LIMIT 1", text: id) { string($0, 0) }
            return !matches.isEmpty
        }
    }

    public func searchMeetings(query: String, titles: [String: String], limit: Int = 31) throws -> [MeetingSearchResult] {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("meetings/meeting_minutes.sqlite").path) else { return [] }
        return try database("meetings/meeting_minutes.sqlite") { db in
            try registerSearchFunctions(db, titles: titles)
            return try rows(db, sql: """
                SELECT m.id,lillo_title(m.id,m.title),m.created_at,
                  COALESCE((SELECT lillo_excerpt(t.transcript,?1) FROM transcripts t WHERE t.meeting_id=m.id
                    AND lillo_match(t.transcript,?1) ORDER BY COALESCE(t.audio_start_time,0),t.timestamp LIMIT 1),'')
                FROM meetings m WHERE lillo_match(lillo_title(m.id,m.title),?1)
                  OR EXISTS(SELECT 1 FROM transcripts t WHERE t.meeting_id=m.id AND lillo_match(t.transcript,?1))
                ORDER BY julianday(m.created_at) DESC,m.id DESC LIMIT ?2
                """, text: query, limit: limit) {
                    MeetingSearchResult(id: string($0, 0), title: string($0, 1), createdAt: string($0, 2), excerpt: string($0, 3))
                }
        }
    }

    private func registerSearchFunctions(_ db: OpaquePointer, titles: [String: String]) throws {
        let context = Unmanaged.passRetained(SearchTitles(titles)).toOpaque()
        guard sqlite3_create_function_v2(db, "lillo_title", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC, context, { context, _, values in
            guard let context, let values else { return }
            let titles = Unmanaged<SearchTitles>.fromOpaque(sqlite3_user_data(context)).takeUnretainedValue()
            let id = sqlite3_value_text(values[0]).map { String(cString: $0) } ?? ""
            let original = sqlite3_value_text(values[1]).map { String(cString: $0) } ?? ""
            let title = titles.values[id] ?? original
            title.withCString { sqlite3_result_text(context, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        }, nil, nil, { context in
            if let context { Unmanaged<SearchTitles>.fromOpaque(context).release() }
        }) == SQLITE_OK else { throw LibraryFailure.database("Could not register title resolver") }
        guard sqlite3_create_function_v2(db, "lillo_match", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { context, _, values in
            guard let values else { return }
            let text = sqlite3_value_text(values[0]).map { String(cString: $0) } ?? ""
            let query = sqlite3_value_text(values[1]).map { String(cString: $0) } ?? ""
            sqlite3_result_int(context, query.isEmpty || text.range(of: query, options: .caseInsensitive) != nil ? 1 : 0)
        }, nil, nil, nil) == SQLITE_OK else { throw LibraryFailure.database("Could not register search matcher") }
        guard sqlite3_create_function_v2(db, "lillo_excerpt", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { context, _, values in
            guard let values else { return }
            let text = sqlite3_value_text(values[0]).map { String(cString: $0) } ?? ""
            let query = sqlite3_value_text(values[1]).map { String(cString: $0) } ?? ""
            let excerpt = MeetingSearchResult.preview(text, query: query)
            excerpt.withCString { sqlite3_result_text(context, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        }, nil, nil, nil) == SQLITE_OK else { throw LibraryFailure.database("Could not register search excerpt") }
    }

    public func dictations(limit: Int = 100, offset: Int = 0) throws -> [DictationRecord] {
        let edits = (try? HistoryEdits.snapshot(directory: directory)) ?? [:]
        return try database("history.db") { db in
            try rows(db, sql: """
                SELECT id,title,COALESCE(NULLIF(trim(post_processed_text),''),transcription_text),timestamp
                FROM transcription_history ORDER BY timestamp DESC,id DESC LIMIT ?2 OFFSET ?3
                """, text: "", limit: limit, offset: offset) { statement in
                DictationRecord(id: sqlite3_column_int64(statement, 0), title: string(statement, 1),
                                text: edits["legacy:\(sqlite3_column_int64(statement, 0))"]?.transcript ?? string(statement, 2), timestamp: sqlite3_column_double(statement, 3))
            }
        }
    }

    public func dictationFavourites() throws -> [String: Bool] {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("history.db").path) else { return [:] }
        return try database("history.db") { db in
            let columns: [String] = try rows(db, sql: "SELECT name FROM pragma_table_info('transcription_history') WHERE ?1=''", text: "") { string($0, 0) }
            guard columns.contains("saved") else { return [:] }
            let entries: [(String, Bool)] = try rows(db, sql: "SELECT id,saved FROM transcription_history WHERE ?1=''", text: "") {
                ("legacy:\(sqlite3_column_int64($0, 0))", sqlite3_column_int($0, 1) != 0)
            }
            return Dictionary(uniqueKeysWithValues: entries)
        }
    }

    public func dictationAudio(id: Int64) throws -> URL? {
        try database("history.db") { db in
            let columns: [String] = try rows(db, sql: "SELECT name FROM pragma_table_info('transcription_history') WHERE ?1=''", text: "") { string($0, 0) }
            guard columns.contains("file_name") else { return nil }
            let names: [String] = try rows(db, sql: "SELECT file_name FROM transcription_history WHERE id=?1", text: String(id)) { string($0, 0) }
            guard let name = names.first, !name.isEmpty, name != ".", name != "..",
                  URL(fileURLWithPath: name).lastPathComponent == name, !name.contains("/") else { return nil }
            let root = directory.appendingPathComponent("recordings").resolvingSymlinksInPath()
            let audio = root.appendingPathComponent(name).resolvingSymlinksInPath()
            guard audio.deletingLastPathComponent() == root, FileManager.default.fileExists(atPath: audio.path) else { return nil }
            return audio
        }
    }

    public func latestDictation() throws -> DictationRecord? {
        let edits = (try? HistoryEdits.snapshot(directory: directory)) ?? [:]
        return try database("history.db") { db in
            try registerRecoveryFunctions(db)
            var latest = try rows(db, sql: """
                SELECT id,title,lillo_recovered_text(post_processed_text,transcription_text),timestamp
                FROM transcription_history
                WHERE lillo_has_text(lillo_recovered_text(post_processed_text,transcription_text))
                ORDER BY timestamp DESC,id DESC LIMIT ?2
                """, text: "", limit: 1) {
                    DictationRecord(id: sqlite3_column_int64($0, 0), title: string($0, 1), text: string($0, 2), timestamp: sqlite3_column_double($0, 3))
                }.first
            // Retried records may have had no original text. Include those candidates
            // without scanning every empty row or writing the original SQLite file.
            for (key, edit) in edits where key.hasPrefix("legacy:") {
                guard let text = edit.transcript, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let id = Int64(key.dropFirst(7)) else { continue }
                let records: [DictationRecord] = try rows(db, sql: "SELECT id,title,timestamp FROM transcription_history WHERE id=?1", text: String(id)) {
                    DictationRecord(id: sqlite3_column_int64($0, 0), title: string($0, 1), text: text, timestamp: sqlite3_column_double($0, 2))
                }
                if let record = records.first, latest == nil || record.timestamp > latest!.timestamp || (record.timestamp == latest!.timestamp && record.id >= latest!.id) { latest = record }
            }
            return latest
        }
    }

    public func latestMeetingTranscript() throws -> (createdAt: String, text: String)? {
        let selected: [(String, String)] = try database("meetings/meeting_minutes.sqlite") { db in
            try registerRecoveryFunctions(db)
            return try rows(db, sql: """
                SELECT m.id,m.created_at FROM meetings m
                WHERE ?1='' AND EXISTS(SELECT 1 FROM transcripts t WHERE t.meeting_id=m.id AND lillo_has_text(t.transcript))
                ORDER BY julianday(m.created_at) DESC,m.id DESC LIMIT ?2
                """, text: "", limit: 1) { (string($0, 0), string($0, 1)) }
        }
        guard let (id, created) = selected.first else { return nil }
        return (created, try transcript(meetingID: id))
    }

    private func registerRecoveryFunctions(_ db: OpaquePointer) throws {
        guard sqlite3_create_function_v2(db, "lillo_has_text", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { context, _, values in
            guard let values else { return }
            let value = sqlite3_value_text(values[0]).map { String(cString: $0) } ?? ""
            sqlite3_result_int(context, value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1)
        }, nil, nil, nil) == SQLITE_OK else { throw LibraryFailure.database("Could not register recovery filter") }
        guard sqlite3_create_function_v2(db, "lillo_recovered_text", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { context, _, values in
            guard let values else { return }
            let polished = sqlite3_value_text(values[0]).map { String(cString: $0) } ?? ""
            let raw = sqlite3_value_text(values[1]).map { String(cString: $0) } ?? ""
            let value = polished.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? raw : polished
            value.withCString { sqlite3_result_text(context, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        }, nil, nil, nil) == SQLITE_OK else { throw LibraryFailure.database("Could not register recovery text") }
    }

    public func notes(meetingID: String) throws -> String {
        try database("meetings/meeting_minutes.sqlite") { db in
            let workspace: [String] = try rows(db, sql: "SELECT name FROM sqlite_master WHERE type='table' AND name=?1", text: "lillo_workspace") { string($0, 0) }
            if !workspace.isEmpty {
                let saved: [(String, String)] = try rows(db, sql: "SELECT user_notes,enhanced_notes FROM lillo_workspace WHERE meeting_id=?1", text: meetingID) { (string($0, 0), string($0, 1)) }
                if let (personal, generated) = saved.first {
                    if personal.isEmpty { return generated }
                    if generated.isEmpty { return personal }
                    return "## My notes\n\n\(personal)\n\n## Meeting notes\n\n\(generated)"
                }
            }
            // Older libraries may predate meeting_notes. Absence is not a write
            // migration and must not prevent reading their transcripts.
            let tables: [String] = try rows(db, sql: "SELECT name FROM sqlite_master WHERE type='table' AND name=?1", text: "meeting_notes") { string($0, 0) }
            guard !tables.isEmpty else { return "" }
            return try rows(db, sql: "SELECT COALESCE(notes_markdown,'') FROM meeting_notes WHERE meeting_id=?1", text: meetingID) { string($0, 0) }.first ?? ""
        }
    }

    public func writingRules() throws -> (snippets: [String: String], styles: [String: WritingStyle]) {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("meetings/meeting_minutes.sqlite").path) else { return ([:], [:]) }
        return try database("meetings/meeting_minutes.sqlite") { db in
            let tables: [String] = try rows(db, sql: "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE ?1", text: "lillo_%") { string($0, 0) }
            var snippets: [String: String] = [:], styles: [String: WritingStyle] = [:]
            if tables.contains("lillo_snippets") {
                let values: [(String, String)] = try rows(db, sql: "SELECT trigger,expansion FROM lillo_snippets WHERE ?1='' ORDER BY trigger", text: "") { (string($0, 0), string($0, 1)) }
                for (trigger, expansion) in values { snippets[WritingPreferences.normalizeTrigger(trigger)] = expansion }
            }
            if tables.contains("lillo_styles") {
                let values: [(String, String)] = try rows(db, sql: "SELECT app_id,style FROM lillo_styles WHERE ?1='' ORDER BY app_id", text: "") { (string($0, 0), string($0, 1)) }
                for (app, style) in values { if let value = WritingStyle(rawValue: style) { styles[app] = value } }
            }
            return (snippets, styles)
        }
    }

    private func database<T>(_ relativePath: String, read: (OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(directory.appendingPathComponent(relativePath).path,
                                     &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK, let db = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Database unavailable"
            if let handle { sqlite3_close(handle) }
            throw LibraryFailure.database("Could not open \(relativePath) in \(directory.path): \(message)")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        guard sqlite3_exec(db, "PRAGMA query_only=ON", nil, nil, nil) == SQLITE_OK else {
            throw LibraryFailure.database(String(cString: sqlite3_errmsg(db)))
        }
        do { return try read(db) }
        catch {
            throw LibraryFailure.database("\(relativePath) read failed (SQLite \(sqlite3_extended_errcode(db))): \(error.localizedDescription)")
        }
    }

    private func rows<T>(_ db: OpaquePointer, sql: String, text: String,
                         limit: Int? = nil, offset: Int? = nil, map: (OpaquePointer) -> T) throws -> [T] {
        var pointer: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &pointer, nil) == SQLITE_OK, let statement = pointer else {
            throw LibraryFailure.database("Prepare: " + String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(statement, 1, text, -1, transient) == SQLITE_OK else {
            throw LibraryFailure.database("Could not bind library query")
        }
        if let limit {
            guard sqlite3_bind_int(statement, 2, Int32(min(500, max(1, limit)))) == SQLITE_OK else {
                throw LibraryFailure.database("Could not bind library limit")
            }
        }
        if let offset {
            guard sqlite3_bind_int64(statement, 3, Int64(max(0, offset))) == SQLITE_OK else {
                throw LibraryFailure.database("Could not bind library offset")
            }
        }
        var output: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: output.append(map(statement))
            case SQLITE_DONE: return output
            default: throw LibraryFailure.database("Read: " + String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    private func string(_ statement: OpaquePointer, _ column: Int32) -> String {
        guard let value = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: value)
    }
}
