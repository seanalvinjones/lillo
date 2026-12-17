import Foundation
import SwiftUI
import LilloCore

@MainActor
final class NativeStreamingDictation: ObservableObject {
    static let shared = NativeStreamingDictation()
    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: "nativeStreamingDictation")
            if enabled { Task { try? await warm() } }
            else { Task { await engine.unloadIfIdle() } }
        }
    }
    @Published private(set) var lastFallback: String?
    private let defaults: UserDefaults
    private let executable: URL
    private let model: URL
    let engine: HandyStreamingTranscriber
    private var session: HandyLiveSession?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.object(forKey: "nativeStreamingDictation") as? Bool ?? true
        executable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/lillo-handy-stream-helper")
        model = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Models/parakeet-unified-q8.gguf")
        engine = HandyStreamingTranscriber(executable: executable, model: model,
            idleTimeout: ModelIdlePolicy.load().duration)
    }
    var available: Bool {
        enabled && FileManager.default.isExecutableFile(atPath: executable.path) &&
            FileManager.default.fileExists(atPath: model.path) &&
            ["auto", "en"].contains(NativeRecognitionLanguagePreference.shared.value)
    }
    func warm() async throws {
        guard available else { throw ReduxFailure.unavailable }
        // Do not keep the old dictation engine resident just to be a fallback.
        // A meeting or active legacy request retains its own model safely.
        await NativeEngines.recognition.unloadIfIdle()
        try await engine.warmUp()
    }
    func start(_ id: UUID, ring: RollingAudioPreview, onPartial: @escaping @Sendable (String) async -> Void) -> Bool {
        guard available else { return false }
        let old = session
        old?.cancel()
        lastFallback = nil
        session = HandyLiveSession(id: id, ring: ring, engine: engine, predecessor: old, onPartial: onPartial)
        return true
    }
    func finish(_ id: UUID) async -> String? {
        guard let current = session, current.id == id else { return nil }
        let result = await current.finish()
        guard session?.id == id else { return nil }
        session = nil
        lastFallback = result.fallbackReason
        return result.text
    }
    func cancel(_ id: UUID) { if session?.id == id { session?.cancel() } }
    func shutdown() async {
        session?.cancel()
        if let session { _ = await session.completion.value }
        session = nil
        await engine.shutdown()
    }
}

struct NativeStreamingSetting: View {
    @ObservedObject private var streaming = NativeStreamingDictation.shared
    @ObservedObject private var recording = NativeRecordingModel.shared
    var body: some View {
        NativeSettingRow(title: "Streaming dictation", description: "Recognize English as you speak using Handy’s local Parakeet engine. Your selected model remains available for meetings and recovery.") {
            Toggle("Streaming dictation", isOn: $streaming.enabled).labelsHidden()
                .toggleStyle(NativeToggleStyle(showsLabel: false)).fixedSize()
                .disabled(recording.phase != .idle || recording.isStarting)
        }
    }
}
