import Foundation
import CryptoKit

public struct MeetingSpeakerInterval: Codable, Sendable, Identifiable {
    public var id: String { "\(track):\(speaker):\(start):\(end)" }
    public var speakerKey: String { "\(track):\(speaker)" }
    public let track: String
    public let speaker: String
    public let start: Double
    public let end: Double
}

public struct MeetingSpeakerEvidence: Codable, Sendable {
    public let meetingID: UUID
    public let created: Date
    public let timingIsEstimated: Bool
    public let intervals: [MeetingSpeakerInterval]
}

/// Optional analysis of completed native audio. Never rewrites the transcript or
/// matches identities across tracks. Cluster S1 on two tracks is not one person.
public actor MeetingSpeakerAnalysis {
    private let root: URL
    private let analyze: @Sendable (URL) async throws -> [SpeakerTurn]
    private var busy = false
    public init(root: URL, analyze: @escaping @Sendable (URL) async throws -> [SpeakerTurn]) {
        self.root = root; self.analyze = analyze
    }
    public func read(id: UUID) throws -> MeetingSpeakerEvidence? {
        let path = root.appendingPathComponent(id.uuidString + "/speaker-evidence.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        let metadata = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard metadata.isRegularFile == true, metadata.isSymbolicLink != true, (metadata.fileSize ?? 0) <= 16_000_000 else { throw ReduxFailure.invalidResponse }
        let saved = try JSONDecoder().decode(MeetingSpeakerEvidence.self, from: Data(contentsOf: path))
        guard saved.meetingID == id else { throw ReduxFailure.invalidResponse }
        try validate(saved)
        return saved
    }
    private var nameStore: LibraryEdits {
        LibraryEdits(root: root.deletingLastPathComponent().appendingPathComponent("native-speaker-names"))
    }
    private func nameScope(_ evidence: MeetingSpeakerEvidence) throws -> String {
        try validate(evidence)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let digest = SHA256.hash(data: try encoder.encode(evidence)).map { String(format: "%02x", $0) }.joined()
        return "native-speakers:\(evidence.meetingID.uuidString):\(digest)"
    }
    public func names(for evidence: MeetingSpeakerEvidence) async throws -> [String: String] {
        try await nameStore.read(meetingID: nameScope(evidence)).speakerNames ?? [:]
    }
    public func rename(id: UUID, speaker: String, name: String, expected: MeetingSpeakerEvidence? = nil) async throws -> [String: String] {
        try Task.checkCancellation()
        guard !busy, let evidence = try read(id: id),
              try await NativeMeetings(root: root).records().first(where: { $0.id == id })?.status == .complete else {
            throw ReduxFailure.helper("Finish speaker analysis before naming a voice")
        }
        if let expected, try nameScope(expected) != nameScope(evidence) {
            throw ReduxFailure.helper("Speaker analysis changed. Review the new labels before naming a voice.")
        }
        try Task.checkCancellation()
        let saved = try await nameStore.renameSpeaker(meetingID: nameScope(evidence), speaker: speaker, name: name,
            originalSpeakers: Array(Set(evidence.intervals.map(\.speakerKey))).sorted())
        return saved.speakerNames ?? [:]
    }
    private func validate(_ evidence: MeetingSpeakerEvidence) throws {
        guard evidence.intervals.count <= 100_000 else { throw ReduxFailure.invalidResponse }
        var identities = Set<String>()
        for interval in evidence.intervals {
            guard ["microphone", "system"].contains(interval.track),
                  !interval.speaker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  interval.start.isFinite, interval.end.isFinite,
                  interval.start >= 0, interval.end > interval.start,
                  identities.insert(interval.id).inserted else { throw ReduxFailure.invalidResponse }
        }
    }
    public func identify(id: UUID) async throws -> MeetingSpeakerEvidence {
        guard !busy else { throw ReduxFailure.busy }
        busy = true; defer { busy = false }
        try Task.checkCancellation()
        let store = NativeMeetings(root: root)
        guard let meeting = try await store.records().first(where: { $0.id == id }), meeting.status == .complete else {
            throw ReduxFailure.helper("Finish meeting transcription before identifying speakers")
        }
        let directory = root.appendingPathComponent(id.uuidString)
        let capture = try MeetingCaptureResult.load(directory: directory)
        let anchor = capture.spans.map(\.hostTime).min() ?? 0
        var intervals: [MeetingSpeakerInterval] = []
        for track in capture.tracks.keys.sorted() {
            try Task.checkCancellation()
            guard let audio = capture.tracks[track] else { continue }
            let turns = try await analyze(audio)
            try Task.checkCancellation()
            guard turns.count <= 100_000, turns.allSatisfy({ !$0.speaker.isEmpty && $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start }) else {
                throw ReduxFailure.invalidResponse
            }
            for span in capture.spans where span.source == track {
                let fileStart = Double(span.fileFrame) / span.sampleRate
                let fileEnd = fileStart + Double(span.frames) / span.sampleRate
                for turn in turns {
                    let start = max(fileStart, turn.start), end = min(fileEnd, turn.end)
                    guard end > start else { continue }
                    intervals.append(MeetingSpeakerInterval(track: track, speaker: turn.speaker,
                        start: max(0, span.hostTime - anchor + start - fileStart),
                        end: max(0, span.hostTime - anchor + end - fileStart)))
                    guard intervals.count <= 100_000 else { throw ReduxFailure.invalidResponse }
                }
            }
        }
        try Task.checkCancellation()
        guard try await store.records().first(where: { $0.id == id })?.status == .complete else {
            throw ReduxFailure.helper("Meeting changed while identifying speakers; previous evidence is unchanged")
        }
        try Task.checkCancellation()
        let evidence = MeetingSpeakerEvidence(meetingID: id, created: Date(), timingIsEstimated: capture.timingIsEstimated == true,
            intervals: intervals.sorted { ($0.start, $0.track, $0.speaker) < ($1.start, $1.track, $1.speaker) })
        try validate(evidence)
        let path = directory.appendingPathComponent("speaker-evidence.json")
        let data = try JSONEncoder().encode(evidence)
        guard data.count <= 16_000_000 else { throw ReduxFailure.invalidResponse }
        try data.write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        let handle = try FileHandle(forWritingTo: path)
        defer { try? handle.close() }
        try handle.synchronize()
        return evidence
    }
}
