import Foundation

public struct NativeHistoryRecord: Codable, Identifiable, Sendable, Hashable {
    public let id: UUID
    public let created: Date
    public let audio: URL
    public let raw: String
    public let text: String
    public let completed: Bool
    public init(id: UUID, created: Date, audio: URL, raw: String, text: String, completed: Bool) {
        self.id = id; self.created = created; self.audio = audio
        self.raw = raw; self.text = text; self.completed = completed
    }
}

/// Native-owned records only. The original SQLite library is never modified.
public actor NativeHistory {
    public let root: URL
    public init(root: URL = LibraryStore.productionDirectory.appendingPathComponent("native-recordings")) { self.root = root }

    public func save(_ record: NativeHistoryRecord) throws {
        let directory = root.appendingPathComponent(record.id.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("record.json")
        let data = try JSONEncoder().encode(record)
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    public func records() throws -> [NativeHistoryRecord] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        let edits = (try? HistoryEdits.snapshot(directory: root.deletingLastPathComponent())) ?? [:]
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .compactMap { directory in
                guard let id = UUID(uuidString: directory.lastPathComponent) else { return nil }
                let file = directory.appendingPathComponent("record.json")
                if let data = try? Data(contentsOf: file), let record = try? JSONDecoder().decode(NativeHistoryRecord.self, from: data) {
                    guard let text = edits["native:" + id.uuidString]?.transcript else { return record }
                    return NativeHistoryRecord(id: record.id, created: record.created, audio: record.audio, raw: record.raw, text: text, completed: record.completed)
                }
                // An interrupted save or damaged metadata must not hide other
                // recordings, or hide the recoverable audio from this session.
                let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
                guard let audio = files.first(where: { $0.pathExtension == "caf" }) else { return nil }
                let raw = (try? String(contentsOf: directory.appendingPathComponent("source-transcript.txt"), encoding: .utf8)) ?? ""
                let clean = (try? String(contentsOf: directory.appendingPathComponent("transcript.txt"), encoding: .utf8)) ?? ""
                let date = (try? directory.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
                return NativeHistoryRecord(id: id, created: date, audio: audio, raw: raw,
                    text: edits["native:" + id.uuidString]?.transcript ?? (clean.isEmpty ? raw : clean), completed: !clean.isEmpty)
            }
            .sorted { $0.created == $1.created ? $0.id.uuidString > $1.id.uuidString : $0.created > $1.created }
    }
}
