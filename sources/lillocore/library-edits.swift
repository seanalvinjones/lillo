import Foundation
import CryptoKit

public struct LibraryMeetingEdit: Codable, Sendable, Equatable {
    public let meetingID: String
    public var title: String?
    public var notes: String?
    public var questions: String?
    public var generatedNotes: String?
    public var transcript: String?
    public var speakerNames: [String: String]?
    public var removed: Bool?
    public init(meetingID: String) { self.meetingID = meetingID }
}

/// Native-owned overrides. Never writes to the source meeting databases or audio.
public actor LibraryEdits {
    private static let writeLock = NSRecursiveLock()
    public let root: URL
    public init(root: URL = LibraryStore.productionDirectory.appendingPathComponent("native-library-edits")) { self.root = root }
    public func read(meetingID: String) throws -> LibraryMeetingEdit {
        try Self.read(root: root, meetingID: meetingID)
    }
    public nonisolated static func read(root: URL, meetingID: String) throws -> LibraryMeetingEdit {
        let path = file(meetingID, root: root)
        guard FileManager.default.fileExists(atPath: path.path) else { return LibraryMeetingEdit(meetingID: meetingID) }
        let attributes = try path.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey, .isRegularFileKey])
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              attributes.isSymbolicLink != true, attributes.isRegularFile == true,
              (attributes.fileSize ?? 0) <= 16_000_000 else { throw CocoaError(.fileReadCorruptFile) }
        let saved = try JSONDecoder().decode(LibraryMeetingEdit.self, from: Data(contentsOf: path))
        guard saved.meetingID == meetingID else { throw CocoaError(.fileReadCorruptFile) }
        return saved
    }
    public func titles() throws -> [String: String] {
        try titleSnapshot(strict: true).titles
    }
    /// Meetings hidden from the library, which searches and answers must leave out too.
    public func removedIDs() throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        var result: Set<String> = []
        for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where url.pathExtension == "json" {
            guard let data = try? PrivateFiles.read(url),
                  let saved = try? JSONDecoder().decode(LibraryMeetingEdit.self, from: data), saved.removed == true else { continue }
            result.insert(saved.meetingID)
        }
        return result
    }
    public func titleSnapshot(strict: Bool = false) throws -> (titles: [String: String], unreadable: Int) {
        guard FileManager.default.fileExists(atPath: root.path) else { return ([:], 0) }
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
        var result: [String: String] = [:]
        var unreadable = 0
        for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where url.pathExtension == "json" {
            do {
            let attributes = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey])
            guard attributes.isSymbolicLink != true, (attributes.fileSize ?? 0) <= 16_000_000 else { throw CocoaError(.fileReadCorruptFile) }
            let saved = try JSONDecoder().decode(LibraryMeetingEdit.self, from: Data(contentsOf: url))
            guard file(saved.meetingID).lastPathComponent == url.lastPathComponent else { throw CocoaError(.fileReadCorruptFile) }
            if let title = saved.title { result[saved.meetingID] = title }
            } catch { if strict { throw error }; unreadable += 1 }
        }
        return (result, unreadable)
    }
    public func saveAutomaticDraft(meetingID: String, expected: LibraryMeetingEdit, notes: String) throws -> Bool {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        let current = try read(meetingID: meetingID)
        guard current.transcript == expected.transcript, current.removed != true,
              (current.generatedNotes ?? "").isEmpty else { return false }
        try update(meetingID: meetingID, generatedNotes: notes)
        return true
    }

    @discardableResult
    public func update(meetingID: String, title: String? = nil, notes: String? = nil, questions: String? = nil, generatedNotes: String? = nil, transcript: String? = nil, speakerNames: [String: String]? = nil, removed: Bool? = nil) throws -> LibraryMeetingEdit {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        var edit = try read(meetingID: meetingID)
        if let title { edit.title = title }
        if let notes { edit.notes = notes }
        if let questions { edit.questions = questions }
        if let generatedNotes { edit.generatedNotes = generatedNotes }
        if let transcript { edit.transcript = transcript }
        if let speakerNames { edit.speakerNames = speakerNames }
        if let removed { edit.removed = removed }
        let data = try JSONEncoder().encode(edit)
        // A file above the read limit could never be opened again, so keep the previous one.
        guard data.count <= 16_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = file(meetingID)
        try data.write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        let handle = try FileHandle(forWritingTo: path)
        defer { try? handle.close() }
        try handle.synchronize()
        return edit
    }
    /// The summary, edits and speaker names of a deleted meeting leave with it.
    public func remove(meetingID: String, recycleRoot: URL? = nil) throws {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        try PrivateFiles.recycle(file(meetingID), into: recycleRoot, as: "notes-")
    }
    private func file(_ id: String) -> URL {
        Self.file(id, root: root)
    }
    private nonisolated static func file(_ id: String, root: URL) -> URL {
        let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(key + ".json")
    }

    public func renameSpeaker(meetingID: String, speaker: String, name: String, originalSpeakers: [String]) throws -> LibraryMeetingEdit {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, !name.contains(":"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw SpeakerFailure("Speaker name must be 1–80 characters without control characters or a colon")
        }
        var names = try read(meetingID: meetingID).speakerNames ?? [:]
        let sources = Set(originalSpeakers).filter { (names[$0] ?? $0) == speaker }
        guard !sources.isEmpty else { throw SpeakerFailure("Speaker not found in this meeting") }
        let aggregate: Set<String> = ["Overlapping speakers", "Other participants", "Screen audio", "System audio", "system"]
        guard sources.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !aggregate.contains($0) }) else {
            throw SpeakerFailure("Unseparated or overlapping voices cannot be assigned to one person")
        }
        guard !originalSpeakers.contains(where: { !sources.contains($0) && (names[$0] ?? $0) == name }) else {
            throw SpeakerFailure("That name is already assigned to another speaker")
        }
        for source in sources { names[source] = name }
        return try update(meetingID: meetingID, speakerNames: names)
    }
    private struct SpeakerFailure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
