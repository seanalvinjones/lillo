import Foundation
import CryptoKit

public struct MeetingQuestionRecord: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let created: Date
    public let question: String
    public let answer: MeetingAnswer
}

/// Separate native-owned question history for both original and native meetings.
public actor MeetingAnswers {
    private static let writeLock = NSRecursiveLock()
    private struct Document: Codable { let meetingID: String; var entries: [MeetingQuestionRecord] }
    public let root: URL
    public init(root: URL = LibraryStore.productionDirectory.appendingPathComponent("native-meeting-answers")) { self.root = root }
    public func read(meetingID: String) throws -> [MeetingQuestionRecord] {
        let path = file(meetingID)
        guard FileManager.default.fileExists(atPath: path.path) else { return [] }
        let document = try JSONDecoder().decode(Document.self, from: PrivateFiles.read(path))
        guard document.meetingID == meetingID else { throw CocoaError(.fileReadCorruptFile) }
        return document.entries
    }
    @discardableResult
    public func append(meetingID: String, question: String, answer: MeetingAnswer) throws -> [MeetingQuestionRecord] {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        try Task.checkCancellation()
        var entries = try read(meetingID: meetingID)
        entries.append(MeetingQuestionRecord(id: UUID(), created: Date(), question: question, answer: answer))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = file(meetingID)
        try JSONEncoder().encode(Document(meetingID: meetingID, entries: entries)).write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        let handle = try FileHandle(forWritingTo: path)
        defer { try? handle.close() }
        try handle.synchronize()
        return entries
    }
    /// The questions about a deleted meeting leave with it.
    public func remove(meetingID: String, recycleRoot: URL? = nil) throws {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        try PrivateFiles.recycle(file(meetingID), into: recycleRoot, as: "questions-")
    }
    private func file(_ id: String) -> URL {
        let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(key + ".json")
    }
}
