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
    var frontmostApp: () -> String?
    var warm: () async throws -> Void
    var recognize: (URL, Bool) async throws -> String
    var shutdown: () async -> Void
    var preferences: () async throws -> WritingPreferences
    var polish: (String, WritingStyle) async throws -> String
    var paste: (String) -> Bool
    // Nil uses the native overlay; a supplied sink must never create windows.
    var presentation: ((String) -> Void)? = nil
    var levelPresentation: (([Double]) -> Void)? = nil
    var configuredPolish: ((String, WritingStyle, WritingPreferences) async throws -> String)? = nil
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
                NativeHistoryRetry.shared.cancel()
                NativeHistoryPlayback.shared.stop()
                NativePaste.cancelPendingSubmit()
                NativeMeetingModel.shared.cancelSpeakerAnalysis()
                try microphone.start(in: directory, inputUID: NativeAudioSettings.shared.inputUID, onLevel: level)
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
            }, frontmostApp: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
            warm: {
                if streaming.available {
                    do { try await streaming.warm(); return } catch {}
                }
                try await recognition.warmUp()
            },
            recognize: { try await recognition.transcribe(floatAudio: $0, finishCurrentOnCancellation: $1) },
            shutdown: { NativeRecordingSound.shared.end(playStop: false); await streaming.shutdown(); await recognition.shutdown() },
            preferences: { try await WritingPreferencesStore().load() },
            polish: { try await LocalPolisher(style: $1).polish($0).text },
            paste: { NativePaste.submit($0) },
            configuredPolish: { text, style, preferences in
                try await NativeConfiguredPolishing.polish(text, style: style, preferences: preferences)
            }, warmPolish: { try await NativeConfiguredPolishing.warm() },
            retainModel: { if !streaming.available { await recognition.retainModel(for: $0) } },
            releaseModel: { id in Task { await recognition.releaseModel(for: id) } },
            startStreaming: { id, partial in streaming.start(id, ring: microphone.preview, onPartial: partial) },
            finishStreaming: { await streaming.finish($0) },
            cancelStreaming: { streaming.cancel($0) })
    }
}
