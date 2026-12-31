import Foundation

public struct NativeMeetingSegment: Codable, Identifiable, Sendable, Hashable {
    public let id: UUID
    public let source: String
    public let start: Double
    public let end: Double
    public var text: String
    public init(source: String, start: Double, end: Double, text: String) {
        id = UUID(); self.source = source; self.start = start; self.end = end; self.text = text
    }
}

public struct NativeMeeting: Codable, Identifiable, Sendable, Hashable {
    public enum Status: String, Codable, Sendable { case recording, transcribing, complete, interrupted, failed }
    public let id: UUID
    public let created: Date
    public internal(set) var directory: URL
    public var title: String
    // Only newly recorded, unnamed meetings opt in. Old records stay untouched.
    public var needsTitle: Bool?
    public var status: Status
    public var segments: [NativeMeetingSegment]
    public var notes: String
    public var questions: String
    public var error: String?
    public init(id: UUID, directory: URL, title: String, created: Date = Date()) {
        self.id = id; self.directory = directory; self.title = title; self.created = created
        status = .recording; segments = []; notes = ""; questions = ""
    }
    public var transcript: String {
        segments.sorted { $0.start < $1.start }.map { $0.source == "imported" ? $0.text : "\($0.source == "microphone" ? "Microphone" : "System audio")\n\($0.text)" }.joined(separator: "\n\n")
    }
    public static func merging(_ existing: [NativeMeetingSegment], _ incoming: [NativeMeetingSegment]) -> [NativeMeetingSegment] {
        var result = existing
        for item in incoming {
            if let index = result.firstIndex(where: { $0.source == item.source && abs($0.start - item.start) < 0.0001 && abs($0.end - item.end) < 0.0001 }) {
                result[index] = item
            } else { result.append(item) }
        }
        return result.sorted { $0.start < $1.start }
    }
}

public actor NativeMeetings {
    private static let writeLock = NSRecursiveLock()
    public let root: URL
    public init(root: URL = LibraryStore.productionDirectory.appendingPathComponent("native-meetings")) { self.root = root }

    public func importTranscript(from url: URL) throws -> NativeMeeting {
        guard ["txt", "md"].contains(url.pathExtension.lowercased()) else {
            throw TranscriptImportError("Choose a .txt or .md transcript.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 1_000_001) ?? Data()
        guard data.count <= 1_000_000 else { throw TranscriptImportError("Transcript must be smaller than 1 MB.") }
        guard var text = String(data: data, encoding: .utf8) else { throw TranscriptImportError("Transcript must contain UTF-8 text.") }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranscriptImportError("The transcript is empty.") }
        let title = String(url.deletingPathExtension().lastPathComponent.prefix(200))
        let id = UUID()
        var record = NativeMeeting(id: id, directory: root.appendingPathComponent(id.uuidString),
            title: title.isEmpty ? "Imported meeting" : title)
        record.status = .complete
        record.segments = [NativeMeetingSegment(source: "imported", start: 0, end: 0, text: text)]
        try save(record)
        return record
    }

    public func save(_ meeting: NativeMeeting) throws {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        let directory = root.appendingPathComponent(meeting.id.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("meeting.json")
        try JSONEncoder().encode(meeting).write(to: file, options: .atomic)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    public func records() throws -> [NativeMeeting] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).compactMap { directory in
            guard let id = UUID(uuidString: directory.lastPathComponent) else { return nil }
            if let record = try? stored(id: id) { return record }
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            guard files.contains(where: { $0.pathExtension == "caf" }) else { return nil }
            let created = (try? directory.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            var recovered = NativeMeeting(id: id, directory: directory, title: "Recovered meeting", created: created)
            recovered.status = .interrupted
            recovered.error = "Meeting metadata was interrupted. The original audio is available for transcription."
            return recovered
        }.sorted { $0.created > $1.created }
    }

    public func edit(id: UUID, title: String? = nil, notes: String? = nil, questions: String? = nil) throws -> NativeMeeting {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        var meeting = try load(id: id)
        if let title { meeting.title = title; meeting.needsTitle = false }
        if let notes { meeting.notes = notes }
        if let questions { meeting.questions = questions }
        try save(meeting)
        return meeting
    }

    /// Production deletion uses the macOS Trash. Tests may provide an isolated
    /// recycle root so the complete meeting directory remains recoverable.
    public func remove(id: UUID, recycleRoot: URL? = nil) throws {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        let source = root.appendingPathComponent(id.uuidString)
        guard FileManager.default.fileExists(atPath: source.path) else { throw CocoaError(.fileNoSuchFile) }
        if let recycleRoot {
            try FileManager.default.createDirectory(at: recycleRoot, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: source, to: recycleRoot.appendingPathComponent(id.uuidString))
        } else {
            _ = try FileManager.default.trashItem(at: source, resultingItemURL: nil)
        }
    }

    public func progress(id: UUID, status: NativeMeeting.Status, segments: [NativeMeetingSegment], error: String? = nil) throws -> NativeMeeting {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        var meeting = try load(id: id)
        meeting.status = status; meeting.segments = segments; meeting.error = error
        try save(meeting)
        return meeting
    }

    public func applyTitle(id: UUID, expected: String, suggestion: String) throws -> Bool {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        var meeting = try load(id: id)
        guard meeting.needsTitle == true, meeting.title == expected,
              let title = LocalNotes.shortTitle(suggestion) else { return false }
        meeting.title = title
        meeting.needsTitle = false
        try save(meeting)
        return true
    }

    public func applyGeneratedNotes(id: UUID, expected: String, generated: String) throws -> Bool {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        let directory = root.appendingPathComponent(id.uuidString)
        var meeting = try stored(id: id)
        guard meeting.notes == expected else {
            try generated.write(to: directory.appendingPathComponent("generated-notes-\(UUID().uuidString).md"), atomically: true, encoding: .utf8)
            return false
        }
        meeting.notes = generated
        try save(meeting)
        return true
    }

    /// The folder decides which meeting this is and where its audio lives. Paths
    /// written inside the file are never followed.
    private func stored(id: UUID) throws -> NativeMeeting {
        let directory = root.appendingPathComponent(id.uuidString)
        let data = try PrivateFiles.read(directory.appendingPathComponent("meeting.json"), maximum: 64_000_000)
        var meeting = try JSONDecoder().decode(NativeMeeting.self, from: data)
        guard meeting.id == id else { throw CocoaError(.fileReadCorruptFile) }
        meeting.directory = directory
        return meeting
    }

    private func load(id: UUID) throws -> NativeMeeting {
        if let meeting = try? stored(id: id) { return meeting }
        guard let recovered = try records().first(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        return recovered
    }
}

public struct MeetingChunk: Sendable, Equatable {
    public let start: Double
    public let duration: Double
    public static func plan(duration: Double, maximum: Double = 30, overlap: Double = 1) -> [Self] {
        guard duration.isFinite, duration > 0, maximum.isFinite, maximum > 0,
              overlap.isFinite, overlap >= 0, overlap < maximum else { return [] }
        var start = 0.0, chunks: [Self] = []
        while start < duration {
            let count = min(maximum, duration - start)
            chunks.append(Self(start: start, duration: count))
            if start + count >= duration { break }
            start += maximum - overlap
        }
        return chunks
    }

    public static func removeRepeatedPrefix(previous: String, next: String) -> String {
        let before = previous.split(whereSeparator: \.isWhitespace).map(String.init)
        let after = next.split(whereSeparator: \.isWhitespace).map(String.init)
        let normalize: (String) -> String = { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let limit = min(before.count, after.count, 20)
        if limit >= 2 {
            for size in stride(from: limit, through: 2, by: -1) {
                if before.suffix(size).map(normalize) == after.prefix(size).map(normalize) {
                    return after.dropFirst(size).joined(separator: " ")
                }
            }
        }
        return next
    }
}

public struct TranscriptImportError: LocalizedError, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}
