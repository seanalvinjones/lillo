import SwiftUI
import AVFoundation
import LilloCore
import LilloOverlay

@MainActor
final class NativeRecordingModel: ObservableObject {
    static let shared = NativeRecordingModel()
    private static weak var overlayOwner: NativeRecordingModel?
    enum Phase { case idle, listening, transcribing, polishing }
    @Published var phase: Phase = .idle { didSet { lastActive = .now; applyPendingShortcutChanges() } }
    @Published var text = ""
    @Published var error: String?
    @Published var recordingURL: URL?
    @Published var shortcutsEnabled = false
    @Published var shortcutLabel = "fn"
    @Published var skipShortcutLabel = "fn+home"
    @Published var meetingShortcutLabel = "option+shift+m"
    @Published var cancelShortcutLabel = "escape"
    enum ShortcutTarget { case dictation, skip, meeting, cancel }
    @Published private(set) var editingShortcut: ShortcutTarget?
    private var resumeShortcutsAfterEditing = false
    @Published private(set) var pendingShortcut: ShortcutTarget?
    private var pendingReset: String?

    func requestShortcutEdit(_ target: ShortcutTarget, reset: String? = nil) {
        guard !closing else { return }
        if phase != .idle || isStarting {
            pendingShortcut = target
            pendingReset = reset
            return
        }
        beginShortcutEdit(target)
        if let reset { finishShortcutEdit(reset) }
    }

    func cancelShortcutEdit() {
        pendingShortcut = nil
        pendingReset = nil
        finishShortcutEdit(nil)
    }

    // Keep the binding that started this recording active until it finishes.
    private func applyPendingShortcutChanges() {
        guard !closing, phase == .idle, !isStarting else { return }
        shortcuts.holdToTalk = holdToTalk
        guard let target = pendingShortcut else { return }
        let reset = pendingReset
        pendingShortcut = nil
        pendingReset = nil
        requestShortcutEdit(target, reset: reset)
    }

    func beginShortcutEdit(_ target: ShortcutTarget) {
        guard phase == .idle, !isStarting, !closing else { return }
        if editingShortcut == nil { resumeShortcutsAfterEditing = shortcutsEnabled }
        shortcuts.disable(); shortcutsEnabled = false
        editingShortcut = target; error = nil
    }
    func finishShortcutEdit(_ value: String?) {
        guard let target = editingShortcut else { return }
        if let value {
            guard let parsed = Shortcut(value), target != .meeting || parsed.key != nil else {
                error = "Choose a supported shortcut. Meetings need a key as well as modifiers."; return
            }
            let proposed = [target == .dictation ? value : shortcutLabel,
                            target == .skip ? value : skipShortcutLabel,
                            target == .meeting ? value : meetingShortcutLabel,
                            target == .cancel ? value : cancelShortcutLabel].compactMap(Shortcut.init)
            guard proposed.count == 4, proposed.enumerated().allSatisfy({ index, binding in !proposed.dropFirst(index + 1).contains(binding) }) else {
                error = "Choose different shortcuts for dictation, meetings, skip and cancel."; return
            }
            switch target {
            case .dictation: shortcutLabel = value
            case .skip: skipShortcutLabel = value
            case .meeting: meetingShortcutLabel = value
            case .cancel: cancelShortcutLabel = value
            }
            runtime.defaults.set(shortcutLabel, forKey: "nativeDictationShortcut")
            runtime.defaults.set(skipShortcutLabel, forKey: "nativeSkipShortcut")
            runtime.defaults.set(meetingShortcutLabel, forKey: "nativeMeetingShortcut")
            runtime.defaults.set(cancelShortcutLabel, forKey: "nativeCancelShortcut")
        }
        editingShortcut = nil
        let resume = resumeShortcutsAfterEditing; resumeShortcutsAfterEditing = false
        if resume { toggleShortcuts() }
    }
    @Published var holdToTalk = true {
        didSet {
            if phase == .idle && !isStarting { shortcuts.holdToTalk = holdToTalk }
            runtime.defaults.set(holdToTalk, forKey: "nativeHoldToTalk")
        }
    }
    private let shortcuts = NativeShortcuts()
    var shortcutStatus: [String: Any] {
        ["shortcuts_enabled": shortcutsEnabled,
         "shortcut_tap_active": shortcuts.eventTapActive,
         "shortcut_recording_requested": shortcuts.recordingRequested,
         "dictation_shortcut_transitions": shortcuts.dictationTransitions]
    }
    private var automaticallyPaste = false
    private var forcePolishing = false
    private let history: NativeHistory
    private let runtime: NativeRecordingRuntime
    @Published var showDictationPreview: Bool {
        didSet { runtime.defaults.set(showDictationPreview, forKey: "nativeShowDictationPreview") }
    }
    private var created = Date()
    private var recordID: UUID?
    private var overlayConfigured = false
    private var waveformLevels = Array(repeating: 0.0, count: 12)
    private var operation: UUID?
    private var work: Task<Void, Never>?
    private var directory: URL?
    private var raw = ""
    private var polishInput = ""
    @Published private var requestingPermission = false { didSet { applyPendingShortcutChanges() } }
    var isStarting: Bool { requestingPermission }
    private var warming: Task<Void, any Error>?
    private var polishWarming: Task<Void, Never>?
    private var polishLeaseRefresh: Task<Void, Never>?
    private var previewWork: Task<Void, Never>?
    private var usingStreaming = false
    private var progressive: (polisher: ProgressivePolisher, settings: WritingPreferences)?
    private(set) var lastRecognitionPath = "none"
    private var skipRequested = false
    private var closing = false
    private var shutdownWork: Task<Void, Never>?
    private var pasteConfirmation: Task<Void, Never>?
    private var lastActive = ContinuousClock.now
    /// Time since the last dictation ended, or since launch.
    var idleTime: Duration { phase == .idle && !isStarting ? lastActive.duration(to: .now) : .zero }

    init(runtime: NativeRecordingRuntime = .live()) {
        self.runtime = runtime
        showDictationPreview = runtime.defaults.object(forKey: "nativeShowDictationPreview") as? Bool ?? true
        history = NativeHistory(root: runtime.root)
        var importedHoldToTalk = true
        if runtime.loadExisting, let data = try? Data(contentsOf: LibraryStore.productionDirectory.appendingPathComponent("settings_store.json")),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let settings = object["settings"] as? [String: Any] ?? object
            if let hold = settings["push_to_talk"] as? Bool { importedHoldToTalk = hold }
            if let bindings = settings["bindings"] as? [String: [String: Any]] {
                shortcutLabel = bindings["transcribe"]?["current_binding"] as? String ?? "fn"
                meetingShortcutLabel = bindings["meeting_recording"]?["current_binding"] as? String ?? "option+shift+m"
                shortcuts.skip = Shortcut(bindings["cancel_polishing"]?["current_binding"] as? String ?? "fn+home") ?? shortcuts.skip
                skipShortcutLabel = bindings["cancel_polishing"]?["current_binding"] as? String ?? "fn+home"
                shortcuts.cancel = Shortcut(bindings["cancel"]?["current_binding"] as? String ?? "escape") ?? shortcuts.cancel
                cancelShortcutLabel = bindings["cancel"]?["current_binding"] as? String ?? "escape"
            }
        }
        shortcuts.onStart = { [weak self] in
            Task { @MainActor in
                guard let self, self.shortcuts.recordingRequested else { return }
                await self.start(automaticallyPaste: true)
            }
        }
        shortcuts.onStop = { [weak self] in self?.stop() }
        shortcuts.onCopy = { [weak self] kind in
            Task {
                do { try await NativeCopyCommands.shared.copy(kind) }
                catch { self?.error = error.localizedDescription }
            }
        }
        shortcuts.onMeeting = { Task { await NativeMeetingModel.shared.toggle() } }
        shortcuts.onSkip = { [weak self] in
            guard let self, self.phase == .polishing || self.phase == .transcribing else { return false }
            self.skip(); return true
        }
        shortcuts.onCancel = { [weak self] in
            guard let self, self.phase != .idle else { return false }
            self.cancel(); return true
        }
        shortcutLabel = runtime.defaults.string(forKey: "nativeDictationShortcut") ?? shortcutLabel
        skipShortcutLabel = runtime.defaults.string(forKey: "nativeSkipShortcut") ?? skipShortcutLabel
        meetingShortcutLabel = runtime.defaults.string(forKey: "nativeMeetingShortcut") ?? meetingShortcutLabel
        cancelShortcutLabel = runtime.defaults.string(forKey: "nativeCancelShortcut") ?? cancelShortcutLabel
        shortcuts.cancel = Shortcut(cancelShortcutLabel) ?? shortcuts.cancel
        holdToTalk = runtime.defaults.object(forKey: "nativeHoldToTalk") as? Bool ?? importedHoldToTalk
        shortcuts.holdToTalk = holdToTalk
        if runtime.loadExisting { Task { [weak self] in
            guard let self else { return }
            let recovered = await LastTranscriptStore().dictation()
            if phase == .idle, text.isEmpty { text = recovered }
        } }
    }

    func toggleShortcuts() {
        guard !closing else { return }
        if shortcutsEnabled {
            shortcuts.disable(); shortcutsEnabled = false
            runtime.defaults.set(false, forKey: "nativeShortcutsEnabled")
            cancel(); return
        }
        guard let binding = Shortcut(shortcutLabel) else { error = "Unsupported shortcut: \(shortcutLabel)"; return }
        guard let skip = Shortcut(skipShortcutLabel) else { error = "Unsupported skip shortcut: \(skipShortcutLabel)"; return }
        guard let meeting = Shortcut(meetingShortcutLabel), meeting.key != nil else { error = "Use a key with modifiers for the meeting shortcut."; return }
        guard let cancel = Shortcut(cancelShortcutLabel) else { error = "Unsupported cancel shortcut"; return }
        guard binding != skip, binding != meeting, skip != meeting, meeting != cancel, binding != cancel, skip != cancel else {
            error = "Choose different shortcuts for dictation, meetings, skip and cancel."; return
        }
        do {
            shortcuts.skip = skip
            shortcuts.meeting = meeting
            shortcuts.cancel = cancel
            try shortcuts.enable(binding: binding)
            runtime.defaults.set(shortcutLabel, forKey: "nativeDictationShortcut")
            runtime.defaults.set(skipShortcutLabel, forKey: "nativeSkipShortcut")
            runtime.defaults.set(meetingShortcutLabel, forKey: "nativeMeetingShortcut")
            shortcutsEnabled = true; error = nil
            runtime.defaults.set(true, forKey: "nativeShortcutsEnabled")
            warmModel()
        }
        catch { self.error = error.localizedDescription }
    }

    private func warmModel(forcePolishing: Bool = false) {
        guard !closing else { return }
        warmPolishing(forcePolishing: forcePolishing)
        guard warming == nil else { return }
        let task = Task { try await runtime.warm() }
        warming = task
        Task { [weak self] in
            _ = try? await task.value
            self?.warming = nil
        }
    }

    private func warmPolishing(forcePolishing: Bool) {
        guard !closing else { return }
        if polishWarming == nil {
            polishWarming = Task { [weak self] in
                guard let self else { return }
                defer { self.polishWarming = nil }
                // Disabled cleanup never loads its model. Preparation is not
                // awaited by capture, final recognition, skip or paste.
                guard let preferences = try? await runtime.preferences(), preferences.polishingEnabled || forcePolishing else { return }
                try? await runtime.warmPolish()
            }
        }
    }

    func showIdleLill() {
        guard phase == .idle, !closing, runtime.presentation == nil else { return }
        overlay("idle")
    }

    private func overlay(_ phase: String) {
        if let presentation = runtime.presentation { presentation(phase); return }
        Self.overlayOwner = self
        if !overlayConfigured {
            lilloNativeOverlayCreate()
            refreshAppearance()
            NativeOverlayPlacement.shared.restoreDefault()
            overlayConfigured = true
        }
        lilloNativeOverlaySetCallbacks({ Task { @MainActor in NativeRecordingModel.overlayOwner?.cancel() } },
            { x, y in Task { @MainActor in NativeOverlayPlacement.shared.saveDragged(x: x, y: y) } },
            { Task { @MainActor in NativeOverlayPlacement.shared.resetDefault() } })
        phase.withCString { lilloNativeOverlayShow($0) }
    }

    func refreshAppearance() {
        guard runtime.presentation == nil else { return }
        let appearance = NativeAppearance.shared
        lilloNativeOverlaySetScale(appearance.lillScale / 100)
        lilloNativeOverlaySetStyle(appearance.lillValue(.width), appearance.lillValue(.recordingHeight),
            appearance.lillValue(.processingHeight), appearance.lillOpacity / 100,
            appearance.lillValue(.blur), appearance.lillValue(.glassFill), appearance.lillValue(.rimHighlight))
    }

    func start(automaticallyPaste: Bool = false, forcePolishing: Bool = false) async {
        guard phase == .idle, !requestingPermission, !closing else { return }
        if let reason = runtime.unavailableReason() { error = reason; shortcuts.resetRecordingIntent(); return }
        requestingPermission = true
        defer { requestingPermission = false }
        pasteConfirmation?.cancel()
        let token = UUID()
        operation = token
        waveformLevels = Array(repeating: 0.0, count: 12)
        recordID = token; created = Date()
        self.automaticallyPaste = automaticallyPaste
        self.forcePolishing = forcePolishing
        skipRequested = false
        await runtime.requestPermission()
        guard operation == token, !Task.isCancelled else { return }
        if let reason = runtime.unavailableReason() { error = reason; operation = nil; shortcuts.resetRecordingIntent(); return }
        await runtime.retainModel(token)
        guard operation == token, !Task.isCancelled else { runtime.releaseModel(token); return }
        do {
            let directory = runtime.root.appendingPathComponent(token.uuidString)
            try runtime.startCapture(directory) { [weak self] level in
                Task { @MainActor [weak self] in
                    guard let self, self.operation == token, self.phase == .listening else { return }
                    // Each bar samples a different moment of the microphone envelope.
                    // Preserve real speech dynamics instead of cloning one volume into every bar.
                    self.waveformLevels.removeFirst()
                    self.waveformLevels.append(level.isFinite ? min(1, max(0, level)) : 0)
                    let levels = self.waveformLevels
                    if let present = self.runtime.levelPresentation { present(levels) }
                    else if self.runtime.presentation == nil {
                        levels.withUnsafeBufferPointer { lilloNativeOverlaySetLevels($0.baseAddress, Int32($0.count)) }
                    }
                }
            }
            self.directory = directory
            discardProgressivePolish()
            raw = ""; polishInput = ""; error = nil; recordingURL = nil
            phase = .listening
            overlay("recording")
            warmModel(forcePolishing: forcePolishing)
            refreshPolishLeaseWhileListening(token: token, forcePolishing: forcePolishing)
            previewWork = nil
            usingStreaming = runtime.startStreaming(token) { [weak self] value in
                await MainActor.run {
                    guard let self, self.operation == token, self.phase == .listening else { return }
                    if let polisher = self.progressive?.polisher { Task { await polisher.observe(value) } }
                    guard self.showDictationPreview, self.runtime.presentation == nil else { return }
                    let visible = value.split(whereSeparator: \.isWhitespace).suffix(LiveTranscript.wordLimit).joined(separator: " ")
                    lilloNativeOverlaySetTranscript(visible)
                }
            }
            if usingStreaming { prepareProgressivePolish(token: token, forcePolishing: forcePolishing) }
            if !usingStreaming && showDictationPreview { beginPreview(token: token) }
        } catch { runtime.releaseModel(token); self.error = error.localizedDescription; operation = nil; shortcuts.resetRecordingIntent() }
    }

    func stop() {
        shortcuts.resetRecordingIntent()
        if requestingPermission { operation = nil; return }
        guard phase == .listening, let token = operation, let directory else { return }
        do {
            let audio = try runtime.stopCapture()
            recordingURL = audio
            phase = .transcribing
            polishLeaseRefresh?.cancel(); polishLeaseRefresh = nil
            previewWork?.cancel()
            let pendingPreview = previewWork
            overlay("processing")
            let forcePolishing = self.forcePolishing
            let finishStreaming = usingStreaming
            work = Task {
                // Settings are independent of audio conversion and recognition.
                // Snapshot them at release, but still require them before output.
                let preferenceRead = Task { try await runtime.preferences() }
                defer { preferenceRead.cancel() }
                do {
                    let streamed = finishStreaming ? await runtime.finishStreaming(token) : nil
                    try Task.checkCancellation()
                    guard operation == token else { return }
                    let recognized: String
                    if let streamed, !streamed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        recognized = streamed
                        lastRecognitionPath = "handy-streaming"
                    } else {
                        let destination = directory.appendingPathComponent("recognition.f32")
                        let conversion = Task.detached(priority: .utility) { try ReduxAudio.prepare(recording: audio, destination: destination) }
                        defer { conversion.cancel() }
                        await pendingPreview?.value
                        _ = try await conversion.value
                        try Task.checkCancellation()
                        if let warming { try await warming.value }
                        try Task.checkCancellation()
                        recognized = try await runtime.recognize(destination, false)
                        lastRecognitionPath = finishStreaming ? "batch-recovery" : "batch"
                    }
                    guard operation == token else { return }
                    try recognized.write(to: directory.appendingPathComponent("source-transcript.txt"), atomically: true, encoding: .utf8)
                    raw = recognized
                    polishInput = recognized
                    try await history.save(NativeHistoryRecord(id: token, created: created, audio: audio,
                        raw: recognized, text: recognized, completed: false))
                    guard operation == token else { return }
                    guard !recognized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw ReduxFailure.helper("No speech was recognized. Your audio is saved.")
                    }
                    var preferences = WritingPreferences()
                    do {
                        preferences = try await preferenceRead.value
                        if forcePolishing { preferences.polishingEnabled = true }
                    }
                    catch {
                        guard operation == token, !Task.isCancelled else { return }
                        preferences.polishingEnabled = false
                        self.error = "Custom writing preferences are unavailable; original text is retained. \(error.localizedDescription)"
                    }
                    try Task.checkCancellation()
                    let settings = preferences
                    let plan = await Task.detached(priority: .userInitiated) { settings.prepare(recognized) }.value
                    guard operation == token, !Task.isCancelled else { return }
                    polishInput = plan.text
                    if skipRequested || plan.bypassPolishing { try await finish(plan.text, directory: directory, token: token); return }
                    phase = .polishing
                    let result: String
                    if let polisher = await progressivePolisher(for: settings) {
                        guard operation == token, !Task.isCancelled else { return }
                        progressive = (polisher, settings)
                        result = try await polisher.finish(plan.text).text
                    } else if let configuredPolish = runtime.configuredPolish {
                        result = try await configuredPolish(plan.text, settings)
                    } else { result = try await runtime.polish(plan.text) }
                    guard operation == token else { return }
                    try await finish(result, directory: directory, token: token)
                } catch {
                    guard operation == token else { return }
                    discardProgressivePolish()
                    self.error = "\(error.localizedDescription) Your recording is retained."
                    runtime.releaseModel(token)
                    phase = .idle; operation = nil
                    hideOverlay()
                }
            }
        } catch { runtime.releaseModel(token); runtime.cancelStreaming(token); self.error = error.localizedDescription; phase = .idle; operation = nil; hideOverlay() }
    }

    /// Clean finished sentences while the user is still speaking, so release only
    /// waits for the last few. Nothing here can paste or replace the transcript.
    private func prepareProgressivePolish(token: UUID, forcePolishing: Bool) {
        Task { [weak self, runtime] in
            guard var settings = try? await runtime.preferences() else { return }
            if forcePolishing { settings.polishingEnabled = true }
            guard settings.polishingEnabled, let polisher = await runtime.progressivePolish(settings),
                  let self, self.operation == token, self.phase == .listening else { return }
            self.progressive = (polisher, settings)
        }
    }

    /// Work done under different settings is discarded, never pasted.
    private func progressivePolisher(for settings: WritingPreferences) async -> ProgressivePolisher? {
        if let progressive, progressive.settings == settings { return progressive.polisher }
        discardProgressivePolish()
        return await runtime.progressivePolish(settings)
    }

    private func discardProgressivePolish() {
        guard let polisher = progressive?.polisher else { return }
        progressive = nil
        Task { await polisher.cancel() }
    }

    func skip() {
        if phase == .transcribing { skipRequested = true; return }
        guard phase == .polishing, let directory, let id = recordID else { return }
        work?.cancel(); discardProgressivePolish()
        let token = UUID(); operation = token
        let available = polishInput
        work = Task {
            do { try await finish(available, directory: directory, token: token, record: id) }
            catch { guard operation == token else { return }; runtime.releaseModel(id); self.error = error.localizedDescription; phase = .idle; operation = nil; hideOverlay() }
        }
    }

    func cancel() {
        shortcuts.resetRecordingIntent()
        if let recordID { runtime.releaseModel(recordID); runtime.cancelStreaming(recordID) }
        operation = nil; work?.cancel(); previewWork?.cancel(); discardProgressivePolish()
        pasteConfirmation?.cancel()
        polishLeaseRefresh?.cancel(); polishLeaseRefresh = nil
        if phase == .listening { recordingURL = try? runtime.stopCapture() }
        phase = .idle
        hideOverlay()
    }

    func close() {
        guard !closing else { return }
        closing = true
        shortcuts.disable(); shortcutsEnabled = false; cancel(); warming?.cancel(); polishWarming?.cancel()
        shutdownWork = Task { await runtime.shutdown() }
    }

    func shutdown() async {
        close()
        await shutdownWork?.value
    }

    private func hideOverlay() {
        if let presentation = runtime.presentation { presentation("hidden") }
        else if !closing && overlayConfigured { overlay("idle") }
        else { lilloNativeOverlayHide() }
    }

    private func refreshPolishLeaseWhileListening(token: UUID, forcePolishing: Bool) {
        polishLeaseRefresh?.cancel()
        polishLeaseRefresh = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: self.runtime.polishLeaseRefreshInterval) }
                catch { return }
                guard self.operation == token, self.phase == .listening else { return }
                self.warmPolishing(forcePolishing: forcePolishing)
            }
        }
    }

    private func beginPreview(token: UUID) {
        let ring = runtime.preview
        previewWork = Task {
            let snapshots = LatestPreviewQueue<AudioPreviewSnapshot>()
            var transcript = LiveTranscript()
            let producer = Task { @MainActor in
                var lastFrame: Int64 = 0
                while !Task.isCancelled, self.operation == token, self.phase == .listening {
                    try? await Task.sleep(for: .milliseconds(160))
                    guard !Task.isCancelled, self.operation == token, self.phase == .listening,
                          let snapshot = await Task.detached(priority: .utility, operation: { ring.snapshot() }).value,
                          snapshot.endFrame > lastFrame else { continue }
                    lastFrame = snapshot.endFrame
                    await snapshots.submit(snapshot)
                }
            }
            defer { producer.cancel() }
            while !Task.isCancelled, operation == token, phase == .listening {
                do {
                    guard let snapshot = await snapshots.take() else {
                        try await Task.sleep(for: .milliseconds(30))
                        continue
                    }
                    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("lillo-preview-" + UUID().uuidString)
                    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                    defer { try? FileManager.default.removeItem(at: scratch) }
                    let recording = scratch.appendingPathComponent("window.caf"), prepared = scratch.appendingPathComponent("window.f32")
                    _ = try await Task.detached(priority: .utility) {
                        try snapshot.write(to: recording)
                        return try ReduxAudio.prepare(recording: recording, destination: prepared)
                    }.value
                    if let warming { try await warming.value }
                    try Task.checkCancellation()
                    guard operation == token, phase == .listening else { return }
                    let recognized = try await runtime.recognize(prepared, true)
                    guard !Task.isCancelled, operation == token, phase == .listening else { return }
                    let value = transcript.update(recognized, startFrame: snapshot.startFrame, endFrame: snapshot.endFrame)
                    if runtime.presentation == nil { lilloNativeOverlaySetTranscript(value) }
                } catch {
                    if Task.isCancelled || operation != token || phase != .listening { return }
                    // Preview failure never ends capture or replaces full-audio recognition.
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
    }

    private func finish(_ output: String, directory: URL, token: UUID, record: UUID? = nil) async throws {
        guard operation == token, !Task.isCancelled else { throw CancellationError() }
        let result = PlainPunctuation.clean(output)
        discardProgressivePolish()
        // A new dictation can begin during the save, so take this one's values now.
        let finished = recordingURL.map {
            NativeHistoryRecord(id: record ?? token, created: created, audio: $0, raw: raw, text: result, completed: true)
        }
        runtime.releaseModel(record ?? recordID ?? token)
        text = result; phase = .idle; operation = nil
        // The recognized words are already saved, so the paste does not wait for the disk.
        if automaticallyPaste, runtime.paste(result) { showPastedOnceVisible() }
        else { hideOverlay() }
        do {
            try result.write(to: directory.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
            if let finished { try await history.save(finished) }
        } catch { self.error = "\(error.localizedDescription) The final text was not saved to History; your recording is retained." }
    }

    private func showPastedOnceVisible() {
        pasteConfirmation?.cancel()
        pasteConfirmation = Task { [weak self, runtime] in
            try? await runtime.waitForPaste()
            // A newer recording, cancel or quit owns the Lill from here.
            guard let self, !Task.isCancelled, !self.closing, self.phase == .idle, !self.isStarting else { return }
            self.overlay("pasted")
        }
    }
}

struct NativeRecordingView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var model = NativeRecordingModel.shared
    @ObservedObject private var models = NativeModelSettings.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Native Dictation").font(NativeTypography.section)
                Spacer()
                Button("Done") { dismiss() }.disabled(model.phase != .idle)
            }
            Text("\(models.selected.label) transcribes on this Mac. Cleanup uses the provider chosen in Settings. Shortcut dictation pastes once into your current app; your transcript is also saved.").foregroundStyle(.lilloSecondary).font(NativeTypography.detail)
            HStack {
                Text("Dictation shortcut").foregroundStyle(.lilloSecondary)
                NativeShortcutEditor(recording: model, title: "Dictation shortcut", text: model.shortcutLabel, target: .dictation)
                if model.editingShortcut == nil {
                    Button(model.shortcutsEnabled ? "Disable shortcuts" : "Enable shortcuts") { model.toggleShortcuts() }
                }
            }
            HStack(spacing: 12) {
                if model.phase == .idle {
                    Button("Record", systemImage: "mic.fill") { Task { await model.start() } }
                        .buttonStyle(NativeControlButtonStyle(primary: true))
                } else if model.phase == .listening {
                    Button("Stop recording", systemImage: "stop.fill") { model.stop() }
                } else {
                    ProgressView().controlSize(.small)
                    Text(model.phase == .transcribing ? "Transcribing" : "Polishing")
                }
                if model.phase == .polishing || model.phase == .transcribing { Button("Skip polishing") { model.skip() } }
                if model.phase != .idle { Button("Cancel", role: .cancel) { model.cancel() } }
                Spacer()
            }
            if let error = model.error { Text(error).foregroundStyle(.red).font(NativeTypography.detail).textSelection(.enabled) }
            ScrollView {
                Text(model.text.isEmpty ? "Your transcription will appear here." : model.text)
                    .foregroundStyle(model.text.isEmpty ? .secondary : .primary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }.scrollIndicators(.hidden).background(NativeScrollChrome())
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Button("Copy transcription", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.text, forType: .string)
                }.disabled(model.text.isEmpty)
                if let url = model.recordingURL {
                    Button("Show saved recording") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
        }.padding(24).frame(width: 640, height: 520)
    }
}
