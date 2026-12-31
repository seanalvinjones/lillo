import Foundation

public struct HistoryEdit: Codable, Sendable, Equatable {
    public var favourite: Bool?
    public var removed = false
    public var transcript: String?
    public init() {}
}

/// Native metadata only. Audio and the original history database are untouched.
public actor HistoryEdits {
    private static let lock = NSLock()
    private let file: URL
    public init(directory: URL = LibraryStore.productionDirectory) {
        file = directory.appendingPathComponent("native-preferences/history-edits.json")
    }
    public func snapshot() throws -> [String: HistoryEdit] { try read() }
    public nonisolated static func snapshot(directory: URL) throws -> [String: HistoryEdit] {
        let file = directory.appendingPathComponent("native-preferences/history-edits.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: HistoryEdit].self, from: PrivateFiles.read(file))
    }
    public nonisolated static func withLockedSnapshot<T>(directory: URL, operation: ([String: HistoryEdit]) throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        return try operation(snapshot(directory: directory))
    }
    private func read() throws -> [String: HistoryEdit] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: HistoryEdit].self, from: PrivateFiles.read(file))
    }
    public func update(id: String, favourite: Bool? = nil, removed: Bool? = nil, transcript: String? = nil, onlyIfMissing: Bool = false) throws -> [String: HistoryEdit] {
        guard id.hasPrefix("native:") || id.hasPrefix("legacy:"), id.count <= 100 else { throw CocoaError(.validationMissingMandatoryProperty) }
        Self.lock.lock(); defer { Self.lock.unlock() }
        try Task.checkCancellation()
        var all = try read()
        var entry = all[id] ?? HistoryEdit()
        if onlyIfMissing && (entry.removed || entry.transcript != nil) { return all }
        if let favourite { entry.favourite = favourite }
        if let removed { entry.removed = removed }
        if let transcript { entry.transcript = transcript }
        all[id] = entry
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(all).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.synchronize()
        return all
    }
}
