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
        })
    }
    @Published private(set) var activeID: String?
    @Published private(set) var revision = 0
    @Published private(set) var error: String?
    private let recognize: (URL) async throws -> String
    private let unavailable: () -> String?
    private var work: Task<Void, Never>?
    private var stopped = false
    init(recognize: @escaping (URL) async throws -> String, unavailable: @escaping () -> String? = { nil }) {
        self.recognize = recognize; self.unavailable = unavailable
    }
    private var attempted = Set<String>()
    func recover(_ entries: [NativeHistoryEntry], directory: URL) async {
        for entry in entries where entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard !stopped, !Task.isCancelled else { return }
            if attempted.contains(entry.id) { continue }
            while activeID != nil || unavailable() != nil {
                guard !stopped, !Task.isCancelled else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard !Task.isCancelled, !attempted.contains(entry.id) else { continue }
            start(entry, directory: directory, automatic: true)
            await wait()
        }
    }
    func start(_ entry: NativeHistoryEntry, directory: URL, automatic: Bool = false) {
        guard activeID == nil, !stopped else { return }
        if let reason = unavailable() { if !automatic { error = reason }; return }
        attempted.insert(entry.id)
        activeID = entry.id; error = nil
        work = Task {
            defer { activeID = nil; work = nil; revision += 1 }
            do {
                let store = HistoryEdits(directory: directory)
                if automatic, let edit = try await store.snapshot()[entry.id], edit.removed || edit.transcript != nil { return }
                let audio: URL?
                if let id = entry.legacyID { audio = try await LibraryStore(directory: directory).dictationAudio(id: id) }
                else { audio = entry.audio }
                guard let audio, FileManager.default.fileExists(atPath: audio.path) else {
                    if automatic { return }
                    throw RetryFailure("The recording is unavailable. Your existing transcript is unchanged.")
                }
                try Task.checkCancellation()
                let text = try await recognize(audio).trimmingCharacters(in: .whitespacesAndNewlines)
                try Task.checkCancellation()
                guard !text.isEmpty else { throw RetryFailure("No speech was found. Your existing transcript is unchanged.") }
                _ = try await store.update(id: entry.id, transcript: text, onlyIfMissing: automatic)
            } catch {
                if !(error is CancellationError), !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
    func cancel() { work?.cancel() }
    func wait() async { await work?.value }
    func shutdown() async { stopped = true; cancel(); await wait() }
}
private struct RetryFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
