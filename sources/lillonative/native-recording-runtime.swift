import AppKit
import AVFoundation
import LilloCore

/// OS boundaries for the real recording controller. Tests substitute these
/// boundaries, not a parallel imitation of the controller's lifecycle.
@MainActor
struct NativeRecordingRuntime {
    var root: URL
    var defaults: UserDefaults
    var loadExisting: Bool = true
    var startCapture: (URL, @escaping @Sendable (Double) -> Void) throws -> Void
    var stopCapture: () throws -> URL
    var preview: RollingAudioPreview
    var requestPermission: () async -> Void
    var unavailableReason: () -> String?
    var warm: () async throws -> Void
    var recognize: (URL, Bool) async throws -> String
    var shutdown: () async -> Void
    var preferences: () async throws -> WritingPreferences
    var polish: (String) async throws -> String
    var paste: (String) -> Bool
    /// Returns when the pasted text is visible in its app, or after a short limit.
    var waitForPaste: () async throws -> Void = {}
    // Nil uses the native overlay; a supplied sink must never create windows.
    var presentation: ((String) -> Void)? = nil
    var levelPresentation: (([Double]) -> Void)? = nil
    var configuredPolish: ((String, WritingPreferences) async throws -> String)? = nil
    /// Nil means this dictation is cleaned in one request after release.
    var progressivePolish: (WritingPreferences) async -> ProgressivePolisher? = { _ in nil }
    var warmPolish: () async throws -> Void = {}
    var polishLeaseRefreshInterval: Duration = .seconds(600)
    var retainModel: (UUID) async -> Void = { _ in }
    var releaseModel: (UUID) -> Void = { _ in }

    var startStreaming: (UUID, @escaping @Sendable (String) async -> Void) -> Bool = { _, _ in false }
    var finishStreaming: (UUID) async -> String? = { _ in nil }
    var cancelStreaming: (UUID) -> Void = { _ in }

    static func live() -> Self {
        let microphone = MicrophoneRecorder()
        let recognition = NativeEngines.recognition
        let streaming = NativeStreamingDictation.shared
        return Self(root: LibraryStore.productionDirectory.appendingPathComponent("native-recordings"),
            defaults: .standard,
            startCapture: { directory, level in
                NativeHistoryRetry.shared.interrupt()
                NativeHistoryPlayback.shared.stop()
                NativePaste.cancelPendingSubmit()
                NativeMeetingModel.shared.cancelSpeakerAnalysis()
                try microphone.start(in: directory, inputUID: NativeAudioSettings.shared.recordingUID, onLevel: level)
                NativeRecordingSound.shared.begin(NativeAudioSettings.shared.sound)
            }, stopCapture: {
                defer { NativeRecordingSound.shared.end() }
                return try microphone.stop()
            }, preview: microphone.preview,
            requestPermission: {
                if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                }
            }, unavailableReason: {
                if NativeVocabularyCapture.shared.isBusy { return "Finish the vocabulary recording first." }
                if NativeAppConflict.isRunning { return "Quit the current Lillo app before starting native dictation so only one app records." }
                if NativeModelSettings.shared.preparing != nil { return "The selected model is still preparing." }
                if !NativeModelSettings.shared.engineAvailable { return "Select a model again before recording; the previous engine could not be restored." }
                return nil
            },
            warm: {
                if streaming.available {
                    do { try await streaming.warm(); return } catch {}
                }
                try await recognition.warmUp()
            },
            recognize: { try await recognition.transcribe(floatAudio: $0, finishCurrentOnCancellation: $1) },
            shutdown: { NativeRecordingSound.shared.end(playStop: false); await streaming.shutdown(); await recognition.shutdown() },
            preferences: { try await WritingPreferencesStore().load() },
            polish: { try await LocalPolisher().polish($0).text },
            paste: { NativePaste.submit($0) },
            waitForPaste: { try await NativePaste.waitForLanding() },
            configuredPolish: { text, preferences in
                try await NativeConfiguredPolishing.polish(text, preferences: preferences)
            }, progressivePolish: { await NativeConfiguredPolishing.progressive($0) },
            warmPolish: { try await NativeConfiguredPolishing.warm() },
            retainModel: { if !streaming.available { await recognition.retainModel(for: $0) } },
            releaseModel: { id in Task { await recognition.releaseModel(for: id) } },
            startStreaming: { id, partial in streaming.start(id, ring: microphone.preview, onPartial: partial) },
            finishStreaming: { await streaming.finish($0) },
            cancelStreaming: { streaming.cancel($0) })
    }
}
