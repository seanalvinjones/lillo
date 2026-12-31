import Foundation

public struct HistoryRetentionItem: Sendable, Equatable {
    public let id: String
    public let created: Date
    public let saved: Bool
    public init(id: String, created: Date, saved: Bool) {
        self.id = id
        self.created = created
        self.saved = saved
    }
}

public enum HistoryRetentionPeriod: String, CaseIterable, Sendable {
    case never, preserveLimit = "preserve_limit", days3, weeks2, months3
    public var age: TimeInterval? {
        switch self { case .days3: 3 * 86400; case .weeks2: 14 * 86400; case .months3: 90 * 86400; default: nil }
    }
    public func candidates(_ records: [NativeHistoryRecord], saved: Set<UUID>, limit: Int, now: Date) -> [NativeHistoryRecord] {
        let eligible = records.filter { $0.completed && !saved.contains($0.id) }
            .sorted { $0.created == $1.created ? $0.id.uuidString > $1.id.uuidString : $0.created > $1.created }
        if self == .never { return [] }
        if self == .preserveLimit { return Array(eligible.dropFirst(max(0, limit))) }
        guard let age else { return [] }
        return eligible.filter { now.timeIntervalSince($0.created) > age }
    }

    public func removalIDs(_ items: [HistoryRetentionItem], limit: Int, now: Date) -> [String] {
        guard self != .never else { return [] }
        let eligible = items.filter { !$0.saved }
            .sorted { $0.created == $1.created ? $0.id > $1.id : $0.created > $1.created }
        if self == .preserveLimit { return eligible.dropFirst(max(0, limit)).map(\.id) }
        guard let age else { return [] }
        return eligible.filter { now.timeIntervalSince($0.created) > age }.map(\.id)
    }
}

extension NativeHistory {
    /// Recycle an explicit, already-planned set of native-owned recording
    /// folders. This includes interrupted records, but never follows symlinks
    /// or accepts an identifier that is not present in the store.
    public func recycle(ids: Set<UUID>, recycle: @Sendable (URL) throws -> Void) throws -> Int {
        guard !ids.isEmpty else { return 0 }
        let rootValues = try root.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard rootValues.isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
        let recordsByID = Dictionary(try records().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard ids.allSatisfy({ recordsByID[$0] != nil }) else { throw CocoaError(.fileNoSuchFile) }
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        var count = 0
        for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
            try Task.checkCancellation()
            let record = recordsByID[id]!
            let directory = root.appendingPathComponent(id.uuidString)
            let values = try directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard values.isSymbolicLink != true, values.isDirectory == true,
                  directory.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL == canonicalRoot,
                  record.audio.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL == directory.resolvingSymlinksInPath().standardizedFileURL
            else { throw CocoaError(.fileWriteNoPermission) }
            try recycle(directory)
            count += 1
        }
        return count
    }

    /// Only complete native-owned UUID directories may leave this store. The
    /// caller supplies a recoverable recycler, never permanent deletion.
    public func recycleExpired(period: HistoryRetentionPeriod, limit: Int, now: Date = Date(),
                               recycle: @Sendable (URL) throws -> Void) throws -> Int {
        guard period != .never else { return 0 }
        let rootValues = try root.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard rootValues.isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
        let records = try records()
        return try HistoryEdits.withLockedSnapshot(directory: root.deletingLastPathComponent()) { edits in
            let saved = Set(records.filter { edits["native:" + $0.id.uuidString]?.favourite == true }.map(\.id))
            let candidates = period.candidates(records, saved: saved, limit: limit, now: now)
            let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
            var count = 0
            for record in candidates {
                try Task.checkCancellation()
                let directory = root.appendingPathComponent(record.id.uuidString)
                let values = try directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                guard values.isSymbolicLink != true, values.isDirectory == true,
                      directory.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL == canonicalRoot,
                      record.audio.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL == directory.resolvingSymlinksInPath().standardizedFileURL
                else { throw CocoaError(.fileWriteNoPermission) }
                try recycle(directory)
                count += 1
            }
            return count
        }
    }
}
