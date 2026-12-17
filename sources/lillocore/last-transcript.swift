import Foundation

/// One recovery interface for native records and the original read-only library.
public struct LastTranscriptStore: Sendable {
    private let library: LibraryStore
    private let dictations: NativeHistory
    private let meetings: NativeMeetings
    private let edits: HistoryEdits
    private let meetingEdits: LibraryEdits
    public init(directory: URL = LibraryStore.productionDirectory) {
        edits = HistoryEdits(directory: directory)
        meetingEdits = LibraryEdits(root: directory.appendingPathComponent("native-library-edits"))
        library = LibraryStore(directory: directory)
        dictations = NativeHistory(root: directory.appendingPathComponent("native-recordings"))
        meetings = NativeMeetings(root: directory.appendingPathComponent("native-meetings"))
    }
    public func dictation() async -> String {
        let overrides = (try? await edits.snapshot()) ?? [:]
        let native = try? await dictations.records().first { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let original = try? await library.latestDictation()
        if let native, original == nil || native.created.timeIntervalSince1970 >= original!.timestamp {
            if let text = overrides["native:" + native.id.uuidString]?.transcript { return text }
            return native.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? native.raw : native.text
        }
        if let original, let text = overrides["legacy:\(original.id)"]?.transcript { return text }
        return original?.text ?? ""
    }
    public func meeting() async -> String {
        let native = try? await meetings.records().first { !$0.transcript.isEmpty }
        let original = try? await library.latestMeetingTranscript()
        if let original {
            if let native, let date = Self.date(original.createdAt), native.created >= date {
                return (try? await meetingEdits.read(meetingID: "native:" + native.id.uuidString).transcript) ?? native.transcript
            }
            return original.text
        }
        guard let native else { return "" }
        return (try? await meetingEdits.read(meetingID: "native:" + native.id.uuidString).transcript) ?? native.transcript
    }
    private static func date(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value) { return date }
        let sqlite = DateFormatter()
        sqlite.locale = Locale(identifier: "en_US_POSIX"); sqlite.timeZone = TimeZone(secondsFromGMT: 0)
        sqlite.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let date = sqlite.date(from: value) { return date }
        sqlite.dateFormat = "yyyy-MM-dd"
        return sqlite.date(from: value)
    }
}
