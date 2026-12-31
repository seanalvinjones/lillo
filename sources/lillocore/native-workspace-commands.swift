import Foundation

/// CLI workspace writes go through the same native-owned stores as the UI.
/// The original SQLite library and imported settings remain read-only.
public actor NativeWorkspaceCommands {
    public static let operations: Set<String> = ["notes.get", "notes.save", "meeting.rename", "meeting.remove", "speaker.rename", "templates", "search"]
    private let library: LibraryStore
    private let edits: LibraryEdits
    private let meetings: NativeMeetings
    private let speakers: MeetingSpeakerAnalysis
    private let recycleRoot: URL?
    public init(directory: URL = LibraryStore.productionDirectory, recycleRoot: URL? = nil) {
        library = LibraryStore(directory: directory)
        edits = LibraryEdits(root: directory.appendingPathComponent("native-library-edits"))
        meetings = NativeMeetings(root: directory.appendingPathComponent("native-meetings"))
        speakers = MeetingSpeakerAnalysis(root: directory.appendingPathComponent("native-meetings"), analyze: { _ in throw ReduxFailure.unavailable })
        self.recycleRoot = recycleRoot
    }

    public func handle(_ data: Data) async -> Data {
        do {
            try Task.checkCancellation()
            guard let request = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let operation = request["operation"] as? String, Self.operations.contains(operation),
                  let payload = request["payload"] as? [String: Any] else { throw Failure("Invalid workspace request") }
            let result: Any
            switch operation {
            case "speaker.rename":
                let id = try string(payload, "meeting_id", maximum: 500)
                let speaker = try string(payload, "speaker", maximum: 500)
                let name = try string(payload, "name", maximum: 320)
                if id.hasPrefix("native:") {
                    guard let uuid = UUID(uuidString: String(id.dropFirst(7))) else { throw Failure("Invalid native meeting") }
                    let names = try await speakers.rename(id: uuid, speaker: speaker, name: name)
                    result = ["meeting_id": "native:" + uuid.uuidString, "speaker_names": names, "transcript_unchanged": true] as [String: Any]
                } else {
                    guard try await library.containsMeeting(id: id) else { throw Failure("Meeting not found") }
                    let speakers = try await library.speakers(meetingID: id)
                    try Task.checkCancellation()
                    _ = try await edits.renameSpeaker(meetingID: id, speaker: speaker, name: name, originalSpeakers: speakers)
                    result = ["meeting_id": id, "transcript": try await library.transcript(meetingID: id)]
                }
            case "search":
                let query = try string(payload.merging(["query": ""]) { current, _ in current }, "query", maximum: 500, allowEmpty: true)
                let titles = try await edits.titles()
                let removed = try await edits.removedIDs()
                let originals = try await library.searchMeetings(query: query, titles: titles, limit: 31 + removed.count)
                    .filter { !removed.contains($0.id) }
                var rows: [[String: String]] = originals.map {
                    ["id": $0.id, "title": $0.title, "created_at": $0.createdAt, "excerpt": $0.excerpt, "origin": "legacy"]
                }
                for meeting in try await meetings.records() {
                    try Task.checkCancellation()
                    let transcript = meeting.transcript
                    guard query.isEmpty || meeting.title.range(of: query, options: .caseInsensitive) != nil || transcript.range(of: query, options: .caseInsensitive) != nil else { continue }
                    rows.append(["id": "native:" + meeting.id.uuidString, "title": meeting.title,
                                 "created_at": meeting.created.formatted(.iso8601), "excerpt": MeetingSearchResult.preview(transcript, query: query), "origin": "native"])
                }
                let parser = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
                fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let dated = rows.map { row in
                    let raw = row["created_at"] ?? ""
                    let date = raw.count == 10 ? raw + "T00:00:00Z" : raw.replacingOccurrences(of: " ", with: "T")
                    return (date: fractional.date(from: date) ?? parser.date(from: date) ?? .distantPast, row: row)
                }.sorted { ($0.date, $0.row["id"] ?? "") > ($1.date, $1.row["id"] ?? "") }
                rows = dated.map(\.row)
                result = ["meetings": Array(rows.prefix(30)), "has_more": rows.count > 30, "limit": 30] as [String: Any]
            case "templates": result = MeetingNoteTemplate.allCases.map { ["id": $0.rawValue, "name": $0.label] }
            case "meeting.remove":
                let id = try string(payload, "meeting_id", maximum: 500)
                if id.hasPrefix("native:") {
                    guard let uuid = UUID(uuidString: String(id.dropFirst(7))),
                          try await meetings.records().contains(where: { $0.id == uuid }) else { throw Failure("Native meeting not found") }
                    try Task.checkCancellation()
                    guard try await meetings.records().first(where: { $0.id == uuid }).map({ ![.recording, .transcribing].contains($0.status) }) == true else {
                        throw Failure("Stop this meeting before removing it")
                    }
                    try await meetings.remove(id: uuid, recycleRoot: recycleRoot)
                    try? await edits.remove(meetingID: "native:" + uuid.uuidString, recycleRoot: recycleRoot)
                    try? await MeetingAnswers(root: meetings.root.deletingLastPathComponent().appendingPathComponent("native-meeting-answers"))
                        .remove(meetingID: "native:" + uuid.uuidString, recycleRoot: recycleRoot)
                    result = ["meeting_id": "native:" + uuid.uuidString, "removed": true, "recoverable": true,
                              "original_unchanged": true] as [String: Any]
                } else {
                    guard try await library.containsMeeting(id: id) else { throw Failure("Meeting not found") }
                    try Task.checkCancellation()
                    _ = try await edits.update(meetingID: id, removed: true)
                    result = ["meeting_id": id, "removed": true, "recoverable": true,
                              "original_unchanged": true] as [String: Any]
                }
            case "notes.get", "notes.save", "meeting.rename":
                let id = try string(payload, "meeting_id", maximum: 500)
                let notes = operation == "notes.save" ? try string(payload, "notes", maximum: 100_000, allowEmpty: true) : nil
                let title = operation == "meeting.rename" ? try string(payload, "title", maximum: 500) : nil
                if id.hasPrefix("native:") {
                    guard let uuid = UUID(uuidString: String(id.dropFirst(7))),
                          var meeting = try await meetings.records().first(where: { $0.id == uuid }) else { throw Failure("Native meeting not found") }
                    if operation != "notes.get" {
                        try Task.checkCancellation()
                        meeting = try await meetings.edit(id: uuid, title: title, notes: notes)
                    }
                    let draft = try await edits.read(meetingID: "native:" + uuid.uuidString)
                    result = ["meeting_id": "native:" + uuid.uuidString, "title": meeting.title,
                              "user_notes": meeting.notes, "questions": meeting.questions, "enhanced_notes": draft.generatedNotes ?? ""]
                } else {
                    guard try await library.containsMeeting(id: id) else { throw Failure("Meeting not found") }
                    var edit = try await edits.read(meetingID: id)
                    if operation != "notes.get" {
                        try Task.checkCancellation()
                        edit = try await edits.update(meetingID: id, title: title, notes: notes)
                    }
                    let original = try await library.notes(meetingID: id)
                    result = ["meeting_id": id, "user_notes": edit.notes ?? original,
                              "enhanced_notes": edit.generatedNotes ?? "", "questions": edit.questions ?? "",
                              "title_override": edit.title as Any? ?? NSNull()] as [String: Any]
                }
            default: throw Failure("Unsupported workspace operation")
            }
            return try JSONSerialization.data(withJSONObject: ["ok": true, "result": result])
        } catch {
            return (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": error.localizedDescription])) ?? Data()
        }
    }

    private func string(_ payload: [String: Any], _ key: String, maximum: Int, allowEmpty: Bool = false) throws -> String {
        guard let value = payload[key] as? String, value.utf8.count <= maximum,
              allowEmpty || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure("Invalid or oversized \(key)")
        }
        return value
    }
    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
