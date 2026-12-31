import Foundation
import Combine
import LilloCore

/// An explicit, single-owner history job. It never pastes or changes source audio.
@MainActor final class NativeHistoryRetry: ObservableObject {
    static let shared = makeLive()
    private static func makeLive() -> NativeHistoryRetry {
        NativeHistoryRetry(recognize: { audio in
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("lillo-history-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let prepared = scratch.appendingPathComponent("audio.f32")
            let conversion = Task.detached(priority: .utility) {
                try ReduxAudio.prepare(recording: audio, destination: prepared)
            }
            _ = try await withTaskCancellationHandler(operation: { try await conversion.value }, onCancel: { conversion.cancel() })
            try Task.checkCancellation()
            return try await NativeEngines.recognition.transcribe(floatAudio: prepared)
        }, unavailable: {
            let recording = NativeRecordingModel.shared, meetings = NativeMeetingModel.shared
            guard recording.phase == .idle, !recording.isStarting,
                  meetings.activeID == nil, meetings.processingID == nil,
                  !meetings.starting, !meetings.stopping, meetings.pendingIDs.isEmpty,
                  NativeModelSettings.shared.preparing == nil else {
                return "Transcription is busy."
            }
            guard NativeModelSettings.shared.engineAvailable else {
                return "Choose a speech model in Models."
            }
            return nil
        }, quiet: { NativeRecordingModel.shared.idleTime >= quietPeriod },
        finishedRecovering: {
            // Dictation streams from its own helper, so the larger model is not needed again.
            if NativeStreamingDictation.shared.available { await NativeEngines.recognition.unloadIfIdle() }
        })
    }
    /// Automatic recovery loads the larger speech model. Between two dictations that
    /// load competes with recognition and cleanup, then the next one throws it away.
    static let quietPeriod: Duration = .seconds(180)
    @Published private(set) var activeID: String?
    @Published private(set) var revision = 0
    @Published private(set) var notices: [String: String] = [:]
    private let recognize: (URL) async throws -> String
    private let unavailable: () -> String?
    private let quiet: () -> Bool
    private let finishedRecovering: () async -> Void
    private let poll: Duration
    private var work: Task<Void, Never>?
    private var stopped = false
    init(recognize: @escaping (URL) async throws -> String, unavailable: @escaping () -> String? = { nil },
         quiet: @escaping () -> Bool = { true }, finishedRecovering: @escaping () async -> Void = {}, poll: Duration = .seconds(1)) {
        self.recognize = recognize; self.unavailable = unavailable
        self.quiet = quiet; self.finishedRecovering = finishedRecovering; self.poll = poll
    }
    private var attempted = Set<String>()
    private var interrupted = false
    func recover(_ entries: [NativeHistoryEntry], directory: URL) async {
        var started = false
        for entry in entries where entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // A dictation interrupts recovery; the entry waits for the next quiet spell.
            while !attempted.contains(entry.id) {
                while activeID != nil || unavailable() != nil || !quiet() {
                    guard !stopped, !Task.isCancelled else { return }
                    do { try await Task.sleep(for: poll) } catch { return }
                }
                guard !stopped, !Task.isCancelled else { return }
                if attempted.contains(entry.id) { break }
                start(entry, directory: directory, automatic: true)
                started = true
                await wait()
            }
        }
        if started, activeID == nil { await finishedRecovering() }
    }
    func start(_ entry: NativeHistoryEntry, directory: URL, automatic: Bool = false) {
        guard activeID == nil, !stopped else { return }
        if let reason = unavailable() { if !automatic { notices[entry.id] = reason }; return }
        attempted.insert(entry.id)
        notices[entry.id] = nil
        activeID = entry.id
        work = Task {
            defer {
                if automatic, interrupted { attempted.remove(entry.id) }
                interrupted = false
                activeID = nil; work = nil; revision += 1
            }
            do {
                let store = HistoryEdits(directory: directory)
                if automatic, let edit = try await store.snapshot()[entry.id], edit.removed || edit.transcript != nil { return }
                let audio: URL?
                if let id = entry.legacyID { audio = try await LibraryStore(directory: directory).dictationAudio(id: id) }
                else { audio = entry.audio }
                guard let audio, FileManager.default.fileExists(atPath: audio.path) else {
                    notices[entry.id] = "Recording unavailable"
                    return
                }
                try Task.checkCancellation()
                let text = PlainPunctuation.clean(try await recognize(audio)).trimmingCharacters(in: .whitespacesAndNewlines)
                try Task.checkCancellation()
                guard !text.isEmpty else {
                    notices[entry.id] = "No speech detected"
                    return
                }
                _ = try await store.update(id: entry.id, transcript: text, onlyIfMissing: automatic)
            } catch is ReduxAudio.EmptyRecording {
                if !Task.isCancelled { notices[entry.id] = "No audio recorded" }
            } catch {
                if !(error is CancellationError), !Task.isCancelled { notices[entry.id] = "Couldn’t transcribe. Try again." }
            }
        }
    }
    func cancel() { work?.cancel() }
    /// Recording needs the speech model now. Automatic recovery tries again later.
    func interrupt() { if work != nil { interrupted = true; cancel() } }
    func wait() async { await work?.value }
    func shutdown() async { stopped = true; cancel(); await wait() }
}
