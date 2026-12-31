import Foundation
import AppKit
import LilloCore
import LilloOverlay

@MainActor
final class NativeControlRouter {
    private let models: NativeModelSettings
    private let state: () -> [String: Any]
    private let skip: () -> Void
    private let cancel: () -> Void
    private let capture: NativeCaptureCommands?
    private let workspace: NativeWorkspaceCommands?
    private let copying: NativeCopyCommands?
    private let generation: NativeGeneration?
    private let allowsRecording: () -> Bool
    private let quit: (() -> Void)?
    private var quitPending = false
    private var quitDelivered = false
    private var selection: Task<Void, Never>?
    private var shutdownWork: Task<Void, Never>?
    private var stopped = false

    init(models: NativeModelSettings, state: @escaping () -> [String: Any],
         skip: @escaping () -> Void, cancel: @escaping () -> Void, capture: NativeCaptureCommands? = nil,
         workspace: NativeWorkspaceCommands? = nil, copying: NativeCopyCommands? = nil, generation: NativeGeneration? = nil,
         allowsRecording: @escaping () -> Bool = { true },
         quit: (() -> Void)? = nil) {
        self.models = models; self.state = state; self.skip = skip; self.cancel = cancel
        self.capture = capture
        self.workspace = workspace
        self.copying = copying
        self.generation = generation
        self.allowsRecording = allowsRecording
        self.quit = quit
    }

    func handle(_ data: Data) async -> Data {
        do {
            try Task.checkCancellation()
            guard !stopped else { throw ControlFailure("Native controls are shutting down") }
            guard let request = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let operation = request["operation"] as? String,
                  let payload = request["payload"] as? [String: Any] else {
                throw ControlFailure("Expected operation and object payload")
            }
            guard !quitPending || operation == "app.quit" || operation == "status" else {
                throw ControlFailure("Native controls are shutting down")
            }
            if NativeGeneration.operations.contains(operation) {
                guard let generation else { throw ControlFailure("Generation controls are unavailable") }
                return await generation.handle(data)
            }
            if NativeWorkspaceCommands.operations.contains(operation) {
                guard let workspace else { throw ControlFailure("Workspace controls are unavailable") }
                return await workspace.handle(data)
            }
            let result: Any
            switch operation {
            case "app.quit":
                guard quit != nil else { throw ControlFailure("Quit control is unavailable") }
                quitPending = true
                result = ["action": "quit", "accepted": true, "forced": false, "pending": true] as [String: Any]
            case "dictation.copy-last", "meeting.copy-last":
                guard let copying else { throw ControlFailure("Copy controls are unavailable") }
                let count = try await copying.copy(operation == "dictation.copy-last" ? .dictation : .meeting)
                result = ["copied": true, "characters": count] as [String: Any]
            case "status": result = state().merging(capture?.status ?? [:]) { _, current in current }
            case "dictation.start", "dictation.stop", "dictation.toggle", "dictation.toggle-polished", "meeting.start", "meeting.stop", "meeting.toggle":
                // Stopping always works. Only starting the microphone needs the owner's permission.
                guard operation.hasSuffix(".stop") || allowsRecording() else { throw ControlFailure(NativeExternalRecording.refusal) }
                guard let capture else { throw ControlFailure("Recording controls are unavailable") }
                try capture.request(operation)
                result = ["accepted": true, "check": "status"] as [String: Any]
            case "models.status":
                result = ["selected_model": models.selected.rawValue,
                          "preparing": models.preparing?.rawValue as Any? ?? NSNull(),
                          "request_pending": selection != nil,
                          "engine_available": models.engineAvailable,
                          "error": models.error as Any? ?? NSNull()] as [String: Any]
            case "models.list":
                result = NativeEngines.Model.approved.map {
                    ["id": $0.rawValue, "name": $0.label, "selected": models.selected == $0] as [String: Any]
                }
            case "models.select":
                guard selection == nil, models.preparing == nil else { throw ControlFailure("Model preparation is already in progress") }
                guard let identifier = payload["model_id"] as? String,
                      let choice = NativeEngines.Model(rawValue: identifier),
                      NativeEngines.Model.approved.contains(choice) else { throw ControlFailure("Choose redux, v3, or v2") }
                // Model setup can take minutes. Acknowledgement is not completion;
                // status reports progress/errors without blocking the control channel.
                selection = Task { [weak self] in
                    guard let self else { return }
                    defer { self.selection = nil }
                    guard !self.stopped, !Task.isCancelled else { return }
                    await self.models.select(choice)
                }
                result = ["accepted": true, "model_id": choice.rawValue, "check": "models.status"] as [String: Any]
            case "models.cancel":
                selection?.cancel(); models.cancelPreparation()
                result = ["accepted": true]
            case "dictation.skip": skip(); result = ["accepted": true]
            case "dictation.cancel":
                if let capture { try capture.request(operation) } else { cancel() }
                result = ["accepted": true]
            default: throw ControlFailure("Unsupported native operation: \(operation)")
            }
            return try JSONSerialization.data(withJSONObject: ["ok": true, "result": result])
        } catch {
            return (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": error.localizedDescription])) ?? Data()
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true; selection?.cancel(); models.cancelPreparation(); capture?.shutdown(); copying?.cancelPending()
        if let generation { shutdownWork = Task { await generation.stop() } }
    }

    func shutdown() async {
        stop()
        await shutdownWork?.value
    }

    func didReply(to data: Data) {
        guard quitPending, !quitDelivered,
              let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              request["operation"] as? String == "app.quit" else { return }
        quitDelivered = true
        quit?()
    }
}

/// Other programs on this Mac can ask Lillo to do things. Recording uses Lillo's
/// own microphone permission, so they may start it only when the owner allows it.
enum NativeExternalRecording {
    static let key = "nativeAllowExternalRecording"
    static let refusal = "Turn on “Let other apps start recording” in Lillo Settings first"
    static var allowed: Bool { UserDefaults.standard.bool(forKey: key) }
}

private struct ControlFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
final class NativeControlHost {
    private static var overlayDiagnostics: [String: Double] {
        #if DEBUG
        return lilloNativeOverlayDiagnostics()
        #else
        return [:]
        #endif
    }
    private var server: LocalControlServer?
    private var router: NativeControlRouter?
    private var shutdownWork: Task<Void, Never>?
    func start() throws {
        guard server == nil, shutdownWork == nil else { return }
        let router = NativeControlRouter(models: .shared, state: {
            ["runtime": "swiftui", "binary": Bundle.main.executablePath ?? "LilloNative", "dictation_phase": String(describing: NativeRecordingModel.shared.phase),
             "dictation_recognition_path": NativeRecordingModel.shared.lastRecognitionPath,
             "streaming_enabled": NativeStreamingDictation.shared.enabled,
             "streaming_available": NativeStreamingDictation.shared.available,
             "streaming_fallback": NativeStreamingDictation.shared.lastFallback ?? "",
             "paste_attempt": NativePaste.lastAttempt,
             "audio_input_count": NativeAudioSettings.shared.inputs.count,
             "audio_input_monitoring": NativeAudioSettings.shared.observingInputs,
             "overlay": Self.overlayDiagnostics,
             "meeting_recording": NativeMeetingModel.shared.activeID != nil,
             "meeting_processing": NativeMeetingModel.shared.processingID != nil]
        }, skip: { NativeRecordingModel.shared.skip() }, cancel: { NativeRecordingModel.shared.cancel() },
        capture: NativeCaptureCommands(recording: .shared, meetings: .live()), workspace: NativeWorkspaceCommands(), copying: .shared,
        generation: NativeGeneration(), allowsRecording: { NativeExternalRecording.allowed }, quit: { NSApp.terminate(nil) })
        let directory = URL(fileURLWithPath: "/tmp/lillo-native-" + UUID().uuidString)
        let server = try LocalControlServer(directory: directory, replied: { data in await router.didReply(to: data) }) { data in await router.handle(data) }
        do {
            let descriptor = try JSONSerialization.data(withJSONObject: ["socket": server.endpoint.path,
                "pid": ProcessInfo.processInfo.processIdentifier, "runtime": "swiftui"])
            let root = LibraryStore.productionDirectory
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let file = root.appendingPathComponent("native-control.json")
            try descriptor.write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            self.router = router; self.server = server
        } catch { server.stop(); router.stop(); throw error }
    }
    func stop() {
        router?.stop(); server?.stop()
        if let router, shutdownWork == nil {
            shutdownWork = Task { await router.shutdown() }
        }
        router = nil; server = nil
    }
    func shutdown() async { stop(); await shutdownWork?.value }
}
