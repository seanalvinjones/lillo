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
                  NativeModelSettings.shared.preparing == nil,
                  NativeModelSettings.shared.engineAvailable else {
                return "Finish recording or model preparation before transcribing again."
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
    func start(_ entry: NativeHistoryEntry, directory: URL) {
        guard activeID == nil, !stopped else { return }
        if let reason = unavailable() { error = reason; return }
        activeID = entry.id; error = nil
        work = Task {
            defer { activeID = nil; work = nil; revision += 1 }
            do {
                let audio: URL?
                if let id = entry.legacyID { audio = try await LibraryStore(directory: directory).dictationAudio(id: id) }
                else { audio = entry.audio }
                guard let audio, FileManager.default.fileExists(atPath: audio.path) else {
                    throw RetryFailure("The recording is unavailable. Your existing transcript is unchanged.")
                }
                try Task.checkCancellation()
                let text = try await recognize(audio).trimmingCharacters(in: .whitespacesAndNewlines)
                try Task.checkCancellation()
                guard !text.isEmpty else { throw RetryFailure("No speech was found. Your existing transcript is unchanged.") }
                _ = try await HistoryEdits(directory: directory).update(id: entry.id, transcript: text)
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
