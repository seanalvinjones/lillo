import AppKit
import AVFoundation
import SwiftUI
import LilloCore

@MainActor
final class NativeMeetingModel: ObservableObject {
    static let shared = NativeMeetingModel()
    @Published var records: [NativeMeeting] = []
    @Published var activeID: UUID?
    @Published var processingID: UUID?
    @Published var starting = false
    @Published var startingID: UUID?
    @Published var stopping = false
    @Published var pendingIDs: [UUID] = []
    @Published var error: String?
    @Published var generatingNotesID: UUID?
    @Published var speakerAnalysisID: UUID?
    @Published var speakerEvidence: [UUID: MeetingSpeakerEvidence] = [:]
    @Published var speakerNames: [UUID: [String: String]] = [:]
    @Published var speakerError: String?
    @Published var speakerReadError: String?
    private var speakerWork: Task<Void, Never>?
    private var speakerReadGeneration = 0
    private var viewedSpeakerMeetingID: UUID?
    private let speakerEngine: ReduxTranscriber
    private let speakerAnalysis: MeetingSpeakerAnalysis
    private var notesWork: Task<Void, Never>?
    private let store: NativeMeetings
    private let directory: URL
    var dataDirectory: URL { directory }
    var answersRoot: URL { directory.appendingPathComponent("native-meeting-answers") }
    private let capture = MeetingCapture()
    private let recognition = NativeEngines.recognition
    private var processing: Task<Void, Never>?
    private var shuttingDown = false

    init(directory: URL = LibraryStore.productionDirectory) {
        self.directory = directory
        store = NativeMeetings(root: directory.appendingPathComponent("native-meetings"))
        let engine = ReduxTranscriber(executable: NativeEngines.helper, models: directory.appendingPathComponent("models/speaker-diarization"), variant: "diarizer")
        speakerEngine = engine
        speakerAnalysis = MeetingSpeakerAnalysis(root: directory.appendingPathComponent("native-meetings"), analyze: { try await engine.diarize(audio: $0) })
        capture.onFailure = { [weak self] message in
            guard let self, let id = self.activeID else { return }
            self.activeID = nil
            Task { @MainActor in
                if let record = self.records.first(where: { $0.id == id }) {
                    _ = try? await self.store.progress(id: id, status: .interrupted, segments: record.segments, error: message)
                }
                self.error = "Capture stopped. Your audio is retained. \(message)"
                await self.refresh()
            }
        }
    }

    func importTranscript(from url: URL) async -> UUID? {
        do {
            let record = try await store.importTranscript(from: url)
            error = nil
            await refresh()
            return record.id
        } catch { self.error = error.localizedDescription; return nil }
    }

    func refresh() async {
        do { records = try await store.records() }
        catch { self.error = error.localizedDescription }
    }

    func generatedDraft(for id: UUID) async throws -> String {
        let edits = LibraryEdits(root: directory.appendingPathComponent("native-library-edits"))
        return try await edits.read(meetingID: "native:" + id.uuidString).generatedNotes ?? ""
    }

    static func recordingTitle(_ title: String?, date: Date = Date()) -> String {
        let cleaned = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return cleaned.isEmpty ? "Meeting " + date.formatted(date: .abbreviated, time: .shortened) : String(cleaned.prefix(240))
    }

    func start(title: String? = nil) async {
        guard !NativeVocabularyCapture.shared.isBusy else { error = "Finish the vocabulary recording first."; return }
        guard activeID == nil, !starting, !stopping, !shuttingDown else { return }
        guard NativeModelSettings.shared.preparing == nil else { error = "Wait for model preparation to finish."; return }
        guard NativeModelSettings.shared.engineAvailable else { error = "Select a model again before recording; the previous engine could not be restored."; return }
        guard !NativeAppConflict.isRunning else {
            error = "Quit the current Lillo app before starting a native meeting recording."; return
        }
        NativeHistoryRetry.shared.cancel()
        NativeHistoryPlayback.shared.stop()
        starting = true; defer { starting = false; startingID = nil }
        cancelSpeakerAnalysis()
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        guard !shuttingDown, !Task.isCancelled else { return }
        let id = UUID()
        startingID = id
        let directory = self.directory.appendingPathComponent("native-meetings/" + id.uuidString)
        var record = NativeMeeting(id: id, directory: directory, title: Self.recordingTitle(title))
        do {
            try Task.checkCancellation()
            try await store.save(record)
            await refresh()
            try Task.checkCancellation()
            try await capture.start(directory: directory, inputUID: NativeAudioSettings.shared.inputUID)
            if shuttingDown || Task.isCancelled {
                _ = try? await capture.stop()
                record.status = .interrupted
                try await store.save(record)
                return
            }
            activeID = id; error = nil
        } catch {
            record.status = error is CancellationError ? .interrupted : .failed
            record.error = error.localizedDescription
            try? await store.save(record)
            self.error = error.localizedDescription
            await refresh()
        }
    }

    func stop(transcribeAfterStopping: Bool = true) async {
        guard let id = activeID else { return }
        stopping = true
        defer { stopping = false }
        activeID = nil
        do {
            _ = try await capture.stop()
            if let record = records.first(where: { $0.id == id }) {
                _ = try await store.progress(id: id, status: transcribeAfterStopping ? .transcribing : .interrupted, segments: record.segments)
            }
            await refresh()
            if transcribeAfterStopping, let record = records.first(where: { $0.id == id }) { transcribe(record) }
        } catch {
            self.error = "Recording stopped: \(error.localizedDescription). Audio is retained."
            if let record = records.first(where: { $0.id == id }) {
                _ = try? await store.progress(id: id, status: .interrupted, segments: record.segments, error: self.error)
            }
            await refresh()
        }
    }

    func toggle() async {
        guard !starting, !stopping, !shuttingDown else { return }
        if activeID != nil { await stop() } else { await start() }
    }

    func transcribe(_ record: NativeMeeting) {
        NativeHistoryRetry.shared.cancel()
        guard !shuttingDown else { return }
        cancelSpeakerAnalysis()
        guard processingID == nil else {
            if processingID != record.id, !pendingIDs.contains(record.id) { pendingIDs.append(record.id) }
            return
        }
        processingID = record.id
        processing = Task {
            let retention = UUID()
            await recognition.retainModel(for: retention)
            defer { Task { await recognition.releaseModel(for: retention) } }
            var segments: [NativeMeetingSegment] = []
            do {
                _ = try await store.progress(id: record.id, status: .transcribing, segments: record.segments)
                await refresh()
                let evidence = try MeetingCaptureResult.load(directory: record.directory)
                guard !evidence.tracks.isEmpty else { throw RecordingFailure.invalidFormat }
                let anchor = evidence.spans.map(\.hostTime).min() ?? 0
                var previous: [String: String] = [:]
                for span in evidence.spans.sorted(by: { $0.hostTime < $1.hostTime }) {
                    guard let audio = evidence.tracks[span.source] else { continue }
                    for chunk in MeetingChunk.plan(duration: Double(span.frames) / span.sampleRate) {
                        try Task.checkCancellation()
                        let time = max(0, span.hostTime - anchor + chunk.start)
                        if let saved = record.segments.first(where: { $0.source == span.source && abs($0.start - time) < 0.0001 && abs($0.end - time - chunk.duration) < 0.0001 }) {
                            segments.append(saved); previous[span.source] = saved.text
                            continue
                        }
                        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("lillo-meeting-" + UUID().uuidString)
                        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                        defer { try? FileManager.default.removeItem(at: scratch) }
                        let prepared = scratch.appendingPathComponent("chunk.f32")
                        let start = Double(span.fileFrame) / span.sampleRate + chunk.start
                        _ = try await Task.detached(priority: .utility) {
                            try ReduxAudio.prepare(recording: audio, destination: prepared, startTime: start, duration: chunk.duration)
                        }.value
                        try Task.checkCancellation()
                        let raw = try await recognition.transcribe(floatAudio: prepared)
                        let text = chunk.start > 0 ? MeetingChunk.removeRepeatedPrefix(previous: previous[span.source] ?? "", next: raw) : raw
                        previous[span.source] = raw
                        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            segments.append(NativeMeetingSegment(source: span.source, start: time, end: time + chunk.duration, text: text))
                        }
                        _ = try await store.progress(id: record.id, status: .transcribing, segments: NativeMeeting.merging(record.segments, segments))
                        await refresh()
                    }
                }
                _ = try await store.progress(id: record.id, status: .complete, segments: segments,
                    error: evidence.timingIsEstimated == true ? "Recovered audio: original track timing was unavailable. Microphone and system tracks may not align." : nil)
            } catch {
                let retained = NativeMeeting.merging(record.segments, segments)
                _ = try? await store.progress(id: record.id, status: .interrupted, segments: retained,
                    error: error is CancellationError ? "Transcription paused. Audio and partial results are saved." : error.localizedDescription)
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
            processingID = nil
            await refresh()
            if !shuttingDown, !pendingIDs.isEmpty {
                let next = pendingIDs.removeFirst()
                if let record = records.first(where: { $0.id == next }) { transcribe(record) }
            }
        }
    }

    func pauseTranscription() { processing?.cancel() }
    func loadSpeakerEvidence(id: UUID) async {
        guard !shuttingDown, !Task.isCancelled else { return }
        speakerReadGeneration += 1
        let generation = speakerReadGeneration
        if viewedSpeakerMeetingID != id { speakerError = nil; speakerReadError = nil }
        viewedSpeakerMeetingID = id
        if speakerEvidence[id] == nil { speakerEvidence = [:]; speakerNames = [:] }
        do {
            let evidence = try await speakerAnalysis.read(id: id)
            var names: [String: String] = [:]
            if let evidence { names = try await speakerAnalysis.names(for: evidence) }
            guard !shuttingDown, !Task.isCancelled, generation == speakerReadGeneration else { return }
            speakerEvidence = evidence.map { [id: $0] } ?? [:]
            speakerNames = evidence == nil ? [:] : [id: names]
            speakerReadError = nil
        } catch {
            guard !shuttingDown, !Task.isCancelled, generation == speakerReadGeneration else { return }
            speakerEvidence = [:]
            speakerNames = [:]
            speakerReadError = "Could not read speaker evidence. Your transcript is unchanged."
        }
    }
    func renameSpeaker(id: UUID, speaker: String, name: String) async {
        guard !shuttingDown, !Task.isCancelled, speakerAnalysisID == nil, let evidence = speakerEvidence[id] else { return }
        do {
            _ = try await speakerAnalysis.rename(id: id, speaker: speaker, name: name, expected: evidence)
            guard !shuttingDown, !Task.isCancelled, viewedSpeakerMeetingID == id else { return }
            speakerError = nil
            await loadSpeakerEvidence(id: id)
        } catch {
            if !shuttingDown, viewedSpeakerMeetingID == id { speakerError = error.localizedDescription }
        }
    }
    func identifySpeakers(_ record: NativeMeeting) {
        guard !shuttingDown, speakerAnalysisID == nil, activeID == nil, processingID == nil, !starting, !stopping,
              record.status == .complete, NativeRecordingModel.shared.phase == .idle, !NativeRecordingModel.shared.isStarting,
              NativeModelSettings.shared.preparing == nil else {
            speakerError = "Finish recording and transcription before identifying speakers."; return
        }
        guard NativeEngines.helper.lastPathComponent == "lillo-asr" else { speakerError = "The native speaker helper is unavailable."; return }
        speakerAnalysisID = record.id; speakerError = nil
        speakerWork = Task {
            do {
                let evidence = try await speakerAnalysis.identify(id: record.id)
                try Task.checkCancellation()
                if viewedSpeakerMeetingID == nil || viewedSpeakerMeetingID == record.id {
                    speakerEvidence = [record.id: evidence]
                    speakerNames = [record.id: [:]]
                }
            } catch {
                if !(error is CancellationError), viewedSpeakerMeetingID == nil || viewedSpeakerMeetingID == record.id {
                    speakerError = error.localizedDescription
                }
            }
            await speakerEngine.shutdown()
            speakerAnalysisID = nil
        }
    }
    func cancelSpeakerAnalysis() { speakerWork?.cancel() }
    func shutdown() async {
        shuttingDown = true
        speakerReadGeneration += 1
        speakerEvidence = [:]
        speakerNames = [:]
        pendingIDs = []
        processing?.cancel(); notesWork?.cancel(); speakerWork?.cancel()
        if activeID != nil { await stop(transcribeAfterStopping: false) }
        await processing?.value
        await notesWork?.value
        await speakerWork?.value
        await speakerEngine.shutdown()
    }
    func generateNotes(_ record: NativeMeeting, template: MeetingNoteTemplate = .general, service: LocalNotes? = nil) {
        guard generatingNotesID == nil, !record.segments.isEmpty, !shuttingDown else { return }
        generatingNotesID = record.id
        notesWork = Task {
            do {
                let notes = try await (service ?? LocalNotes(template: template)).notes(from: record.transcript)
                try Task.checkCancellation()
                let edits = LibraryEdits(root: directory.appendingPathComponent("native-library-edits"))
                try await edits.update(meetingID: "native:" + record.id.uuidString, generatedNotes: notes)
            } catch {
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
            generatingNotesID = nil
            await refresh()
        }
    }
    func cancelNotes() { notesWork?.cancel() }
    func edit(_ record: NativeMeeting, title: String? = nil, notes: String? = nil, questions: String? = nil) async {
        do { _ = try await store.edit(id: record.id, title: title, notes: notes, questions: questions); await refresh() }
        catch { self.error = error.localizedDescription }
    }
    func delete(_ record: NativeMeeting) async -> Bool {
        guard activeID != record.id, processingID != record.id else {
            error = "Stop this meeting before deleting it."
            return false
        }
        pendingIDs.removeAll { $0 == record.id }
        do {
            try await store.remove(id: record.id)
            records.removeAll { $0.id == record.id }
            speakerEvidence[record.id] = nil
            speakerNames[record.id] = nil
            error = nil
            return true
        } catch {
            self.error = "The meeting could not be moved to Trash. \(error.localizedDescription)"
            return false
        }
    }
}
