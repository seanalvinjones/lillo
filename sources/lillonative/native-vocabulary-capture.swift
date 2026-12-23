import SwiftUI
import AVFoundation
import LilloCore

@MainActor
struct NativeVocabularyCaptureRuntime {
    var root: URL
    var permission: () async -> Void
    var unavailable: () -> String?
    var start: (URL) throws -> Void
    var stop: () throws -> URL
    var prepare: (URL, URL) async throws -> URL = { source, _ in source }
    var recognize: (URL) async throws -> String
    var retain: (UUID) async -> Void
    var release: (UUID) -> Void
    var removeTemporary: (URL) -> Void
    var preserve: (URL, URL, String) throws -> URL? = { _, _, _ in nil }
    var claim: (URL, String, String) throws -> Void = { _, _, _ in }
    var discard: (URL) -> Void = { _ in }
    static func live() -> Self {
        let microphone = MicrophoneRecorder(), recognition = NativeEngines.recognition
        return Self(root: FileManager.default.temporaryDirectory.appendingPathComponent("lillo-vocabulary"), permission: {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        }, unavailable: {
            if NativeRecordingModel.shared.phase != .idle || NativeRecordingModel.shared.isStarting || NativeMeetingModel.shared.activeID != nil || NativeMeetingModel.shared.starting || NativeMeetingModel.shared.stopping {
                return "Finish your recording before recording a pronunciation."
            }
            if NativeModelSettings.shared.preparing != nil || !NativeModelSettings.shared.engineAvailable { return "Wait for your speech model to finish preparing." }
            if NativeAppConflict.isRunning { return "Quit the other Lillo app before recording." }
            return nil
        }, start: { url in
            NativeHistoryPlayback.shared.stop()
            try microphone.start(in: url, inputUID: NativeAudioSettings.shared.recordingUID)
        }, stop: { try microphone.stop() }, prepare: { source, destination in
            _ = try await Task.detached(priority: .userInitiated) {
                try ReduxAudio.prepare(recording: source, destination: destination)
            }.value
            return destination
        }, recognize: { try await recognition.transcribe(floatAudio: $0) },
        retain: { await recognition.retainModel(for: $0) }, release: { id in Task { await recognition.releaseModel(for: id) } },
        removeTemporary: { try? FileManager.default.removeItem(at: $0) },
        preserve: { _, source, spoken in try NativePronunciationStore.preserve(source: source, spoken: spoken) },
        claim: { try NativePronunciationStore.claim(sample: $0, spoken: $1, written: $2) },
        discard: { NativePronunciationStore.discard(sample: $0) })
    }
}

private enum NativePronunciationStore {
    private struct Metadata: Codable {
        var spoken: String
        var written: String?
        var audio: String
        var createdAt: Date
    }
    private static var root: URL {
        LibraryStore.productionDirectory.appendingPathComponent("native-pronunciations", isDirectory: true)
    }
    static func preserve(source: URL, spoken: String) throws -> URL {
        let folder = root.appendingPathComponent("pending", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            let suffix = source.pathExtension.isEmpty ? "caf" : source.pathExtension
            let audio = folder.appendingPathComponent("pronunciation").appendingPathExtension(suffix)
            try FileManager.default.copyItem(at: source, to: audio)
            try JSONEncoder().encode(Metadata(spoken: spoken, written: nil, audio: audio.lastPathComponent, createdAt: Date()))
                .write(to: folder.appendingPathComponent("metadata.json"), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: audio.path)
            return folder
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
    static func claim(sample: URL, spoken: String, written: String) throws {
        let metadataURL = sample.appendingPathComponent("metadata.json")
        var metadata = try JSONDecoder().decode(Metadata.self, from: Data(contentsOf: metadataURL))
        metadata.spoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        metadata.written = written.trimmingCharacters(in: .whitespacesAndNewlines)
        try JSONEncoder().encode(metadata).write(to: metadataURL, options: .atomic)
        let destinationRoot = root.appendingPathComponent("samples", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.moveItem(at: sample, to: destinationRoot.appendingPathComponent(sample.lastPathComponent, isDirectory: true))
    }
    static func discard(sample: URL) { try? FileManager.default.removeItem(at: sample) }
}

@MainActor
final class NativeVocabularyCapture: ObservableObject {
    static let shared = NativeVocabularyCapture()
    enum Phase { case idle, starting, listening, transcribing, cancelling }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var result: String?
    @Published private(set) var error: String?
    @Published private(set) var sampleURL: URL?
    var isBusy: Bool { phase != .idle }
    private let runtime: NativeVocabularyCaptureRuntime
    private var operation: UUID?
    private var directory: URL?
    private var held: UUID?
    private var work: Task<Void, Never>?
    init(runtime: NativeVocabularyCaptureRuntime = .live()) { self.runtime = runtime }
    func start() async {
        guard !isBusy else { return }
        if let reason = runtime.unavailable() { error = reason; return }
        if let sampleURL { runtime.discard(sampleURL); self.sampleURL = nil }
        let token = UUID()
        operation = token; phase = .starting; result = nil; error = nil
        await runtime.permission()
        guard operation == token else { return }
        if let reason = runtime.unavailable() { error = reason; operation = nil; phase = .idle; return }
        await runtime.retain(token)
        guard operation == token else { runtime.release(token); return }
        held = token
        let folder = runtime.root.appendingPathComponent(token.uuidString)
        directory = folder
        do { try runtime.start(folder); phase = .listening }
        catch { self.error = error.localizedDescription; finish(folder: folder) }
    }
    func stop() {
        guard phase == .listening, let token = operation, let folder = directory else { return }
        do {
            let audio = try runtime.stop()
            phase = .transcribing
            work = Task { [self] in
                defer { finish(folder: folder) }
                do {
                    let prepared = try await runtime.prepare(audio, folder.appendingPathComponent("pronunciation.f32"))
                    let text = try await runtime.recognize(prepared)
                    try Task.checkCancellation()
                    guard operation == token else { return }
                    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        .replacingOccurrences(of: "[.!?]+$", with: "", options: .regularExpression)
                    guard !clean.isEmpty else { throw NativeVocabularyRule.ValidationError("No speech was detected. Try recording the word again.") }
                    sampleURL = try runtime.preserve(folder, audio, clean)
                    result = clean
                } catch is CancellationError { }
                catch { if operation == token { self.error = error.localizedDescription } }
            }
        } catch { self.error = error.localizedDescription; finish(folder: folder) }
    }
    func cancel() {
        if phase == .idle, let sampleURL {
            runtime.discard(sampleURL); self.sampleURL = nil; result = nil
            return
        }
        operation = nil
        if let work { phase = .cancelling; work.cancel(); return }
        if phase == .listening { _ = try? runtime.stop() }
        if let directory { finish(folder: directory) }
        else { phase = .idle }
    }
    func wait() async { await work?.value }
    func claim(spoken: String, written: String) throws {
        guard let sampleURL else { return }
        try runtime.claim(sampleURL, spoken, written)
        self.sampleURL = nil
    }
    private func finish(folder: URL) {
        runtime.removeTemporary(folder)
        if let held { runtime.release(held); self.held = nil }
        directory = nil; operation = nil; work = nil; phase = .idle
    }
}
