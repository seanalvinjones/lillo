import AVFoundation
import ApplicationServices
import AppKit
import Foundation
import Testing
@testable import LilloCore
@testable import LilloNative

@MainActor
struct NativeShortcutDispatchTests {
    @Test func globeBorrowingPreservesUserChangesAndRestoresOnlyOwnedEmoji() {
        var value: Int32 = 2
        var saved = false
        var driver = GlobeOverride(read: { value }, write: { value = $0 }, owned: false, remember: { saved = $0 })
        driver.setEnabled(true)
        #expect(value == 0 && saved)
        driver.setEnabled(false)
        #expect(value == 2 && !saved)
        driver.setEnabled(true)
        value = 1
        driver.setEnabled(false)
        #expect(value == 1 && !saved)
        for setting: Int32 in [0, 1, 3] {
            value = setting
            driver.setEnabled(true)
            driver.setEnabled(false)
            #expect(value == setting && !saved)
        }
    }

    @Test func companionGlobeEventsAreConsumedWithoutExtraTransitions() throws {
        let shortcuts = NativeShortcuts()
        let fn = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 63, keyDown: true))
        let globe = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 179, keyDown: true))
        #expect(!shortcuts.receive(.keyDown, globe))
        for _ in 0..<2 {
            fn.flags = .maskSecondaryFn
            #expect(shortcuts.receive(.flagsChanged, fn))
            fn.flags = []
            #expect(shortcuts.receive(.flagsChanged, fn))
            #expect(shortcuts.receive(.keyDown, globe))
            #expect(shortcuts.receive(.keyUp, globe))
        }
        #expect(shortcuts.dictationTransitions == 4 && shortcuts.recordingRequested)
        shortcuts.disable()
    }

    @Test func productionRestoresShortcutsWithoutOptingPreviewIntoGlobalInput() {
        func restore(_ id: String? = "ca.theliminals.lillo.portfolio", setup: Bool = true,
                     preference: Bool? = nil, permissions: Bool = true, conflict: Bool = false) -> Bool {
            NativeShortcutStartup.shouldRestore(bundleID: id, setupComplete: setup, preference: preference,
                permissionsReady: permissions, conflictingApp: conflict)
        }
        #expect(restore())
        #expect(restore(preference: true))
        #expect(!restore(preference: false))
        #expect(!restore("ca.theliminals.lillo.native-preview", preference: true))
        #expect(!restore(nil))
        #expect(!restore(setup: false))
        #expect(!restore(permissions: false))
        #expect(!restore(conflict: true))
    }
    @Test func quitWaitsForCleanupWithoutAppKitModalLoopAndOnlyRunsOnce() async throws {
        let termination = NativeTerminationCoordinator()
        var cleanupCalls = 0, finished = false, requests = 0
        let cleanup: @MainActor () async -> Void = {
            cleanupCalls += 1
            try? await Task.sleep(for: .milliseconds(20))
            finished = true
        }
        let terminate: @MainActor () -> Void = {
            #expect(finished)
            requests += 1
            #expect(termination.request(cleanup: cleanup, terminate: {}) == .terminateNow)
        }
        #expect(termination.request(cleanup: cleanup, terminate: terminate) == .terminateCancel)
        #expect(termination.request(cleanup: cleanup, terminate: terminate) == .terminateCancel)
        for _ in 0..<100 where requests == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(cleanupCalls == 1 && requests == 1)
    }
    @Test func modifierEventsLatchAndStopWithoutRegisteringOrPostingEvents() throws {
        let shortcuts = NativeShortcuts()
        #expect(!shortcuts.eventTapActive && shortcuts.dictationTransitions == 0)
        var starts = 0, stops = 0
        shortcuts.onStart = { starts += 1 }
        shortcuts.onStop = { stops += 1 }
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 63, keyDown: true))
        event.flags = .maskSecondaryFn
        #expect(shortcuts.receive(.flagsChanged, event))
        event.flags = []
        #expect(shortcuts.receive(.flagsChanged, event))
        event.flags = .maskSecondaryFn
        #expect(shortcuts.receive(.flagsChanged, event))
        event.flags = []
        #expect(shortcuts.receive(.flagsChanged, event))
        shortcuts.recoverShortcutTap(timeout: true, restored: true)
        let shift = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 56, keyDown: true))
        shift.flags = .maskSecondaryFn
        #expect(!shortcuts.receive(.flagsChanged, shift))
        #expect(starts == 1 && stops == 0 && shortcuts.recordingRequested)
        event.flags = .maskSecondaryFn
        #expect(shortcuts.receive(.flagsChanged, event))
        #expect(starts == 1 && stops == 1 && !shortcuts.recordingRequested)
        #expect(shortcuts.dictationTransitions == 5 && !shortcuts.eventTapActive)
        shortcuts.disable()
    }
    @Test func cancellationClearsPendingTapAndAllowsAnotherRecording() async throws {
        let shortcuts = NativeShortcuts()
        var starts = 0, stops = 0
        shortcuts.onStart = { starts += 1 }
        shortcuts.onStop = { stops += 1 }
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 63, keyDown: true))
        event.flags = .maskSecondaryFn
        _ = shortcuts.receive(.flagsChanged, event)
        event.flags = []
        _ = shortcuts.receive(.flagsChanged, event)
        shortcuts.resetRecordingIntent()
        event.flags = .maskSecondaryFn
        _ = shortcuts.receive(.flagsChanged, event)
        try await Task.sleep(for: .milliseconds(350))
        #expect(starts == 2 && stops == 0 && shortcuts.recordingRequested)
        _ = shortcuts.receive(.tapDisabledByTimeout, event)
        #expect(stops == 1 && !shortcuts.recordingRequested)
        shortcuts.disable()
    }
}

@MainActor
private final class RecordingHarness {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("lillo-controller-" + UUID().uuidString)
    let suite = "lillo-controller-" + UUID().uuidString
    var audio: URL?
    var starts = 0
    var stops = 0
    var pasted: [String] = []
    var presentations: [String] = []
    var meter: (@Sendable (Double) -> Void)?
    var waveforms: [[Double]] = []
    var acceptsPaste = true
    var failRecognition = false
    var delayRecognition = false
    var recognitionPending: [CheckedContinuation<String, any Error>] = []
    var pending: [CheckedContinuation<String, any Error>] = []
    var retainedModels: Set<UUID> = []

    func runtime() -> NativeRecordingRuntime {
        NativeRecordingRuntime(root: root, defaults: UserDefaults(suiteName: suite)!, loadExisting: false,
            startCapture: { [self] directory, level in
                meter = level
                starts += 1
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
                buffer.frameLength = 1600
                for i in 0..<1600 { buffer.floatChannelData![0][i] = 0.1 }
                let archive = try AudioArchive(url: directory.appendingPathComponent("fixture.caf"), format: format)
                archive.append(buffer)
                audio = try archive.finish()
            }, stopCapture: { [self] in stops += 1; return try #require(audio) },
            preview: RollingAudioPreview(), requestPermission: {}, unavailableReason: { nil },
            warm: {},
            recognize: { [self] _, _ in
                if failRecognition { throw ReduxFailure.invalidResponse }
                if delayRecognition { return try await withCheckedThrowingContinuation { recognitionPending.append($0) } }
                return "hello from the fixture"
            }, shutdown: {}, preferences: { WritingPreferences() },
            polish: { [self] _ in try await withCheckedThrowingContinuation { pending.append($0) } },
            paste: { [self] in pasted.append($0); return acceptsPaste },
            presentation: { [self] in presentations.append($0) },
            levelPresentation: { [self] in waveforms.append($0) },
            retainModel: { [self] in retainedModels.insert($0) },
            releaseModel: { [self] in retainedModels.remove($0) })
    }

    func release(_ text: String) {
        let continuations = pending; pending = []
        for continuation in continuations { continuation.resume(returning: text) }
    }

    func clean() {
        releaseRecognition("stale")
        release("stale")
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    func releaseRecognition(_ text: String) {
        let continuations = recognitionPending; recognitionPending = []
        for continuation in continuations { continuation.resume(returning: text) }
    }
}

@MainActor
struct RecordingControllerTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_REAL_STREAMING"] == "1"))
    func realHandyStreamingCompletesThroughControllerWithoutBatchOrMicrophone() async throws {
        let environment = ProcessInfo.processInfo.environment
        let helper = URL(fileURLWithPath: try #require(environment["LILLO_STREAMING_HELPER"]))
        let gguf = URL(fileURLWithPath: try #require(environment["LILLO_STREAMING_MODEL"]))
        let fixture = URL(fileURLWithPath: try #require(environment["LILLO_STREAMING_AUDIO"]))
        let engine = HandyStreamingTranscriber(executable: helper, model: gguf, idleTimeout: .seconds(60))
        let coldStart = Date()
        try await engine.warmUp()
        let loadSeconds = Date().timeIntervalSince(coldStart)
        let warmPID = await engine.processID
        var metrics: [[String: Any]] = []
        for showPreview in [false, true] {
            let harness = RecordingHarness()
            var runtime = harness.runtime()
            let ring = runtime.preview
            var session: HandyLiveSession?, partials = 0, batches = 0
            let audio = try AVAudioFile(forReading: fixture)
            let rate = audio.processingFormat.sampleRate
            runtime.startCapture = { directory, _ in
                harness.starts += 1
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let saved = directory.appendingPathComponent("synthetic.aiff")
                try FileManager.default.copyItem(at: fixture, to: saved)
                harness.audio = saved
                ring.reset(sampleRate: rate)
            }
            runtime.warm = { try await engine.warmUp() }
            runtime.startStreaming = { id, _ in
                session = HandyLiveSession(id: id, ring: ring, engine: engine, onPartial: { _ in
                    await MainActor.run { partials += 1 }
                })
                return true
            }
            runtime.finishStreaming = { id in
                guard session?.id == id else { return nil }
                return await session?.finish().text
            }
            runtime.cancelStreaming = { id in if session?.id == id { session?.cancel() } }
            runtime.recognize = { _, _ in batches += 1; throw ReduxFailure.invalidResponse }
            runtime.preferences = { var value = WritingPreferences(); value.polishingEnabled = false; return value }
            let controller = NativeRecordingModel(runtime: runtime)
            controller.showDictationPreview = showPreview
            await controller.start(automaticallyPaste: true)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 1024))
            while audio.framePosition < audio.length {
                try audio.read(into: buffer)
                ring.append(buffer)
                try await Task.sleep(for: .seconds(Double(buffer.frameLength) / rate))
            }
            let partialsBeforeStop = partials
            let stopped = Date()
            controller.stop()
            for _ in 0..<3000 where harness.pasted.isEmpty && controller.error == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            let final = try #require(harness.pasted.first)
            #expect(harness.pasted.count == 1 && batches == 0)
            #expect(controller.lastRecognitionPath == "handy-streaming")
            #expect(partialsBeforeStop > 0)
            for word in ["notebook", "desk", "design", "alex", "tomorrow", "morning"] {
                #expect(final.lowercased().contains(word), "Missing synthetic fixture word: \(word)")
            }
            #expect(await engine.processID == warmPID)
            metrics.append(["show_preview": showPreview, "partials_before_stop": partialsBeforeStop,
                "stop_to_paste_seconds": Date().timeIntervalSince(stopped), "batch_calls": batches,
                "pastes": harness.pasted.count, "audio_seconds": Double(audio.length) / rate,
                "sample_rate": rate, "path": controller.lastRecognitionPath])
            controller.cancel(); harness.clean()
        }
        await engine.shutdown()
        if let path = environment["LILLO_STREAMING_METRICS"] {
            let data = try JSONSerialization.data(withJSONObject: ["cold_model_load_seconds": loadSeconds, "runs": metrics], options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: path))
        }
    }
    @Test func streamingFinalUsesWritingRulesAndDoesNotRunBatchAgain() async throws {
        let harness = RecordingHarness()
        var runtime = harness.runtime()
        var batches = 0, streams = 0
        runtime.startStreaming = { _, _ in true }
        runtime.finishStreaming = { _ in streams += 1; return "all streamed words including the tail" }
        runtime.recognize = { _, _ in batches += 1; return "wrong batch result" }
        runtime.polish = { text in text }
        let model = NativeRecordingModel(runtime: runtime)
        model.showDictationPreview = false
        defer { model.cancel(); harness.clean() }
        await model.start(automaticallyPaste: true); model.stop()
        try await eventually { !harness.pasted.isEmpty }
        #expect(streams == 1 && batches == 0)
        #expect(harness.pasted.count == 1)
        #expect(harness.pasted[0].contains("including the tail"))
        #expect(model.lastRecognitionPath == "handy-streaming")
    }
    @Test func dashesTheCleanupModelAddsAreNeverPasted() async throws {
        let harness = RecordingHarness()
        var runtime = harness.runtime()
        runtime.startStreaming = { _, _ in true }
        runtime.finishStreaming = { _ in "it works finally" }
        runtime.polish = { _ in "It works \u{2014} finally." }
        let model = NativeRecordingModel(runtime: runtime)
        model.showDictationPreview = false
        defer { model.cancel(); harness.clean() }
        await model.start(automaticallyPaste: true); model.stop()
        try await eventually { !harness.pasted.isEmpty }
        #expect(harness.pasted == ["It works, finally."])
        #expect(model.text == "It works, finally.")
    }
    @Test func speechIsCleanedWhileListeningAndCancelStopsIt() async throws {
        for cancelled in [false, true] {
            let harness = RecordingHarness()
            var runtime = harness.runtime()
            let spoken = "Please send the revised launch plan to Maya and the whole design team. Then book the large room for our review on Friday"
            let calls = PolishCalls()
            var partial: (@Sendable (String) async -> Void)?
            var ready = false, whole = 0
            runtime.startStreaming = { _, send in partial = send; return true }
            runtime.finishStreaming = { _ in spoken }
            runtime.progressivePolish = { _ in
                ready = true
                return ProgressivePolisher { await calls.record($0); return $0.uppercased() }
            }
            runtime.configuredPolish = { text, _ in whole += 1; return text }
            let model = NativeRecordingModel(runtime: runtime)
            model.showDictationPreview = false
            defer { model.cancel(); harness.clean() }
            await model.start(automaticallyPaste: true)
            try await eventually { ready }
            let send = try #require(partial)
            var sent = 0
            while await calls.texts.isEmpty, sent < 200 {
                sent += 1
                await send(spoken + String(repeating: " ", count: sent))
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(await calls.texts.count == 1 && harness.pasted.isEmpty)
            if cancelled {
                model.cancel()
                try await Task.sleep(for: .milliseconds(30))
                #expect(harness.pasted.isEmpty)
                #expect(await calls.texts.count == 1)
            } else {
                model.stop()
                try await eventually { !harness.pasted.isEmpty }
                #expect(harness.pasted == [spoken.uppercased()])
                #expect(await calls.texts.count == 2)
            }
            #expect(whole == 0)
        }
    }
    @Test func failedStreamUsesCompleteRecordingExactlyOnce() async throws {
        let harness = RecordingHarness()
        var runtime = harness.runtime()
        var batches = 0
        runtime.startStreaming = { _, _ in true }
        runtime.finishStreaming = { _ in nil }
        runtime.recognize = { _, _ in batches += 1; return "recovered full recording" }
        runtime.polish = { text in text }
        let model = NativeRecordingModel(runtime: runtime)
        model.showDictationPreview = false
        defer { model.cancel(); harness.clean() }
        await model.start(automaticallyPaste: true); model.stop()
        try await eventually { !harness.pasted.isEmpty }
        #expect(batches == 1 && harness.pasted.count == 1)
        #expect(harness.pasted[0].contains("full recording"))
        #expect(model.lastRecognitionPath == "batch-recovery")
    }
    @Test func lateCancelledStreamCannotPasteOrStartBatchRecovery() async throws {
        let harness = RecordingHarness()
        var runtime = harness.runtime()
        var pending: CheckedContinuation<String?, Never>?
        var batches = 0, cancels = 0
        runtime.startStreaming = { _, _ in true }
        runtime.finishStreaming = { _ in await withCheckedContinuation { pending = $0 } }
        runtime.cancelStreaming = { _ in cancels += 1 }
        runtime.recognize = { _, _ in batches += 1; return "wrong" }
        runtime.polish = { text in text }
        let model = NativeRecordingModel(runtime: runtime)
        model.showDictationPreview = false
        defer { pending?.resume(returning: nil); model.cancel(); harness.clean() }
        await model.start(automaticallyPaste: true); model.stop()
        try await eventually { pending != nil }
        model.cancel()
        pending?.resume(returning: "stale words"); pending = nil
        try await Task.sleep(for: .milliseconds(30))
        #expect(cancels >= 1 && batches == 0 && harness.pasted.isEmpty)
    }
    @Test func settingsLoadOverlapsRecognitionAndStillControlsFinalOutput() async throws {
        let harness = RecordingHarness()
        var runtime = harness.runtime()
        var settingsStarted = false, recognitionStarted = false
        var initialWarmup = false, holdSettings = false
        var finishSettings: CheckedContinuation<WritingPreferences, any Error>?
        var finishRecognition: CheckedContinuation<String, any Error>?
        runtime.preferences = {
            if !holdSettings { initialWarmup = true; return WritingPreferences() }
            settingsStarted = true
            return try await withCheckedThrowingContinuation { finishSettings = $0 }
        }
        runtime.recognize = { _, preview in
            guard !preview else { return "" }
            recognitionStarted = true
            return try await withCheckedThrowingContinuation { finishRecognition = $0 }
        }
        let model = NativeRecordingModel(runtime: runtime)
        model.showDictationPreview = false
        defer {
            finishSettings?.resume(throwing: CancellationError())
            finishRecognition?.resume(throwing: CancellationError())
            model.cancel(); harness.clean()
        }
        await model.start(automaticallyPaste: true)
        try await eventually { initialWarmup }
        holdSettings = true
        model.stop()
        try await eventually { settingsStarted && recognitionStarted }
        finishRecognition?.resume(returning: "charge bee"); finishRecognition = nil
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.pasted.isEmpty)
        var preferences = WritingPreferences()
        preferences.customWords = ["charge bee=>Chargebee"]
        preferences.polishingEnabled = false
        finishSettings?.resume(returning: preferences); finishSettings = nil
        try await eventually { model.phase == .idle }
        #expect(harness.pasted == ["Chargebee"])
    }
    @Test func hiddenPreviewPersistsAndSkipsLiveRecognitionWithoutAffectingFinalDictation() async throws {
        let harness = RecordingHarness()
        var runtime = harness.runtime()
        var liveCalls = 0, finalCalls = 0
        runtime.preferences = { var p = WritingPreferences(); p.polishingEnabled = false; return p }
        runtime.recognize = { _, preview in
            if preview { liveCalls += 1 } else { finalCalls += 1 }
            return "hello from the fixture"
        }
        let model = NativeRecordingModel(runtime: runtime)
        defer { model.cancel(); harness.clean() }
        #expect(model.showDictationPreview)
        model.showDictationPreview = false
        #expect(!NativeRecordingModel(runtime: runtime).showDictationPreview)
        await model.start(automaticallyPaste: true)
        runtime.preview.reset(sampleRate: 16000)
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000)!
        buffer.frameLength = 8000
        for i in 0..<8000 { buffer.floatChannelData![0][i] = 0.1 }
        runtime.preview.append(buffer)
        try await Task.sleep(for: .milliseconds(400))
        #expect(liveCalls == 0 && model.phase == .listening)
        model.stop()
        try await eventually { model.phase == .idle }
        #expect(finalCalls == 1 && harness.pasted == ["hello from the fixture"])
    }
    @Test func longRecordingRenewsPolishingLeaseAndStopsOnCancel() async throws {
        let harness = RecordingHarness()
        var runtime = harness.runtime()
        runtime.polishLeaseRefreshInterval = .milliseconds(30)
        var warmups = 0
        runtime.warmPolish = { warmups += 1 }
        let model = NativeRecordingModel(runtime: runtime)
        defer { model.cancel(); harness.clean() }
        await model.start()
        try await eventually { warmups >= 3 }
        model.cancel()
        let count = warmups
        try await Task.sleep(for: .milliseconds(100))
        #expect(warmups == count && model.phase == .idle)
    }
    @Test func shortcutChangesWaitForIdleAndCanBeCancelled() async {
        let harness = RecordingHarness()
        defer { harness.clean() }
        let model = NativeRecordingModel(runtime: harness.runtime())
        model.phase = .listening
        model.requestShortcutEdit(.dictation)
        #expect(model.pendingShortcut == .dictation && model.editingShortcut == nil)
        model.phase = .transcribing
        model.phase = .polishing
        #expect(model.editingShortcut == nil)
        model.phase = .idle
        #expect(model.editingShortcut == .dictation && model.pendingShortcut == nil)
        model.finishShortcutEdit("command+shift+d")
        model.phase = .transcribing
        model.requestShortcutEdit(.dictation, reset: "fn")
        model.cancelShortcutEdit()
        model.phase = .idle
        #expect(model.shortcutLabel == "command+shift+d")
        model.phase = .polishing
        model.requestShortcutEdit(.dictation, reset: "fn")
        model.phase = .idle
        #expect(model.shortcutLabel == "fn" && model.editingShortcut == nil)
        await model.shutdown()
    }
    @Test func shortcutEditingSavesValidChangesRejectsConflictsAndCancelsWithoutRecording() async throws {
        let harness = RecordingHarness()
        defer { harness.clean() }
        let runtime = harness.runtime()
        let model = NativeRecordingModel(runtime: runtime)
        for _ in 0..<20 {
            model.beginShortcutEdit(.dictation)
            model.finishShortcutEdit("command+shift+d")
            #expect(model.shortcutLabel == "command+shift+d")
            #expect(runtime.defaults.string(forKey: "nativeDictationShortcut") == "command+shift+d")
            #expect(model.editingShortcut == nil && !model.shortcutsEnabled)
            model.beginShortcutEdit(.meeting)
            model.finishShortcutEdit("command+shift+d")
            #expect(model.editingShortcut == .meeting && model.error != nil)
            model.finishShortcutEdit("fn")
            #expect(model.editingShortcut == .meeting)
            model.finishShortcutEdit(nil)
            #expect(model.meetingShortcutLabel == "option+shift+m" && model.editingShortcut == nil)
            model.beginShortcutEdit(.dictation)
            model.finishShortcutEdit("fn")
        }
        #expect(harness.starts == 0 && harness.pasted.isEmpty && model.phase == .idle)
        await model.shutdown()
    }
    @Test(arguments: ["disabled", "unreadable"])
    func forcedCleanupPreservesExactOutputAndPreferenceFailureSafety(mode: String) async throws {
        let harness = RecordingHarness()
        var runtime = harness.runtime()
        runtime.preferences = {
            if mode == "unreadable" { throw CocoaError(.fileReadCorruptFile) }
            var preferences = WritingPreferences()
            preferences.polishingEnabled = false
            return preferences
        }
        var cleanups = 0
        runtime.polish = { _ in cleanups += 1; return "Unexpected rewrite" }
        let model = NativeRecordingModel(runtime: runtime)
        defer { model.cancel(); harness.clean() }
        await model.start(automaticallyPaste: true, forcePolishing: mode == "unreadable")
        model.stop()
        try await eventually { model.phase == .idle }
        #expect(cleanups == 0)
        #expect(harness.pasted == ["hello from the fixture"])
        if mode == "unreadable" { #expect(model.error?.contains("preferences are unavailable") == true) }
    }
    @Test func shutdownWaitsForOwnedCleanupAndIsSharedByConcurrentCallers() async throws {
        let harness = RecordingHarness()
        defer { harness.clean() }
        var runtime = harness.runtime()
        var shutdowns = 0, returned = 0
        var release: CheckedContinuation<Void, Never>?
        runtime.shutdown = { shutdowns += 1; await withCheckedContinuation { release = $0 } }
        let model = NativeRecordingModel(runtime: runtime)
        let first = Task { await model.shutdown(); returned += 1 }
        let second = Task { await model.shutdown(); returned += 1 }
        while release == nil { await Task.yield() }
        #expect(returned == 0 && shutdowns == 1)
        await model.start()
        #expect(harness.starts == 0)
        release?.resume(); release = nil
        await first.value; await second.value
        #expect(returned == 2 && shutdowns == 1)
        await model.shutdown()
        #expect(shutdowns == 1)
    }
    @Test func closingRecordingControllerIsIdempotentAndRejectsNewCapture() async throws {
        let harness = RecordingHarness()
        defer { harness.clean() }
        var runtime = harness.runtime()
        var shutdowns = 0
        runtime.shutdown = { shutdowns += 1 }
        let model = NativeRecordingModel(runtime: runtime)
        model.close(); model.close()
        for _ in 0..<20 { await Task.yield() }
        await model.start(automaticallyPaste: true)
        #expect(shutdowns == 1)
        #expect(harness.starts == 0)
        #expect(model.phase == .idle)
        model.cancel()
    }
    @Test(.enabled(if: lilloCommandInstalled)) func remoteCaptureCommandsUseActualControllerForTwentyCycles() async throws {
        let harness = RecordingHarness()
        var runtime = harness.runtime()
        runtime.preferences = { var preferences = WritingPreferences(); preferences.polishingEnabled = false; return preferences }
        var warmups = 0
        runtime.warmPolish = { warmups += 1 }
        let model = NativeRecordingModel(runtime: runtime)
        let commands = NativeCaptureCommands(recording: model, meetings: NativeMeetingCommands(
            isRecording: { false }, isTransitioning: { false }, start: {}, stop: {}, error: { nil }))
        #expect(commands.status["shortcuts_enabled"] as? Bool == false)
        #expect(commands.status["shortcut_tap_active"] as? Bool == false)
        let settings = NativeModelSettings(runtime: NativeModelRuntime(initial: .redux, defaults: UserDefaults(suiteName: harness.suite)!,
            unavailableReason: { nil }, supportsAdditionalModels: { true }, replace: { _ in }, warm: {}))
        let router = NativeControlRouter(models: settings, state: { [:] }, skip: { model.skip() }, cancel: { model.cancel() }, capture: commands)
        let server = try LocalControlServer(directory: URL(fileURLWithPath: "/tmp/lillo-capture-test-" + UUID().uuidString)) {
            await router.handle($0)
        }
        defer { router.stop(); server.stop(); commands.shutdown(); model.cancel(); harness.clean() }
        let endpoint = server.endpoint, root = harness.root
        func cli(_ action: String, forcePolishing: Bool = false) async throws {
            let response = try await Task.detached {
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = ["lillo", "--json", "dictation", action]
                if forcePolishing { process.arguments?.append("--post-process") }
                var environment = ProcessInfo.processInfo.environment
                environment["LILLO_NATIVE_DATA"] = root.path
                environment["LILLO_CONTROL_SOCKET"] = endpoint.path
                process.environment = environment; process.standardOutput = pipe
                try process.run()
                let result = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw CocoaError(.executableRuntimeMismatch) }
                return result
            }.value
            let value = try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
            #expect(value["accepted"] as? Bool == true)
        }
        for pass in 1...20 {
            try await cli("toggle", forcePolishing: true)
            #expect(throws: (any Error).self) { try commands.request("dictation.start") }
            try await eventually { model.phase == .listening }
            try await eventually { warmups == pass }
            try await cli("toggle")
            try await eventually { !harness.pending.isEmpty }
            #expect(throws: (any Error).self) { try commands.request("dictation.start") }
            try await cli("skip-polishing")
            try await eventually { model.phase == .idle }
            harness.release("Stale polishing result")
            #expect(harness.pasted.count == pass * 2 - 1)
            #expect(harness.pasted.last == "hello from the fixture")
            try await cli("start")
            try await eventually { model.phase == .listening }
            try await cli("stop")
            try await eventually { model.phase == .idle }
            #expect(harness.pending.isEmpty, "Forced polishing must not leak into the next ordinary dictation")
            #expect(warmups == pass, "Ordinary disabled cleanup must not warm its model")
            #expect(harness.pasted.count == pass * 2)
        }
        #expect(harness.starts == 40 && harness.stops == 40)
    }

    @Test func remoteStopDuringPermissionWaitNeverStartsCapture() async throws {
        let harness = RecordingHarness()
        var runtime = harness.runtime()
        var permission: CheckedContinuation<Void, Never>?
        var unavailable: String?
        runtime.unavailableReason = { unavailable }
        runtime.requestPermission = { await withCheckedContinuation { permission = $0 } }
        let model = NativeRecordingModel(runtime: runtime)
        let commands = NativeCaptureCommands(recording: model, meetings: NativeMeetingCommands(
            isRecording: { false }, isTransitioning: { false }, start: {}, stop: {}, error: { nil }))
        defer { commands.shutdown(); permission?.resume(); model.cancel(); harness.clean() }
        try commands.request("dictation.start")
        try await eventually { permission != nil }
        try commands.request("dictation.stop")
        permission?.resume(); permission = nil
        try await eventually { commands.status["dictation_start_pending"] as? Bool == false }
        #expect(model.phase == .idle && harness.starts == 0 && harness.pasted.isEmpty)
        try commands.request("dictation.start")
        try await eventually { permission != nil }
        unavailable = "The model became unavailable while permission was pending"
        permission?.resume(); permission = nil
        try await eventually { commands.status["dictation_start_pending"] as? Bool == false }
        #expect(model.phase == .idle && harness.starts == 0)
        #expect(model.error == unavailable)
        unavailable = nil
        try commands.request("dictation.start")
        try await eventually { permission != nil }
        permission?.resume(); permission = nil
        try await eventually { model.phase == .listening }
        try commands.request("dictation.cancel")
        #expect(model.phase == .idle && harness.starts == 1 && harness.stops == 1)
        commands.shutdown()
        #expect(throws: (any Error).self) { try commands.request("dictation.start") }
    }

    @Test func meetingCommandsCancelPendingStartAndSerializeStop() async throws {
        let harness = RecordingHarness()
        let model = NativeRecordingModel(runtime: harness.runtime())
        var pending: CheckedContinuation<Void, Never>?
        var active = false, stopping = false, starts = 0, stops = 0
        let commands = NativeCaptureCommands(recording: model, meetings: NativeMeetingCommands(
            isRecording: { active }, isTransitioning: { stopping }, start: {
                await withCheckedContinuation { pending = $0 }
                guard !Task.isCancelled else { return }
                starts += 1; active = true
            }, stop: { stopping = true; stops += 1; active = false; stopping = false }, error: { nil }))
        defer { commands.shutdown(); pending?.resume(); model.cancel(); harness.clean() }
        try commands.request("meeting.start")
        try await eventually { pending != nil }
        #expect(throws: (any Error).self) { try commands.request("meeting.start") }
        try commands.request("meeting.stop")
        pending?.resume(); pending = nil
        try await eventually { commands.status["meeting_command_pending"] as? Bool == false }
        #expect(!active && starts == 0)
        try commands.request("meeting.start")
        try await eventually { pending != nil }
        pending?.resume(); pending = nil
        try await eventually { active && commands.status["meeting_command_pending"] as? Bool == false }
        try commands.request("meeting.toggle")
        try await eventually { !active && commands.status["meeting_command_pending"] as? Bool == false }
        #expect(starts == 1 && stops == 1)
    }

    @Test func slowPolishPreparationNeverBlocksRecordingOrSkipPaste() async throws {
        let harness = RecordingHarness()
        var runtime = harness.runtime()
        var preparation: CheckedContinuation<Void, Never>?
        runtime.warmPolish = { await withCheckedContinuation { preparation = $0 } }
        let model = NativeRecordingModel(runtime: runtime)
        defer { preparation?.resume(); model.close(); harness.clean() }
        await model.start(automaticallyPaste: true)
        #expect(model.phase == .listening)
        try await eventually { preparation != nil }
        model.stop()
        try await eventually { !harness.pending.isEmpty }
        model.skip()
        try await eventually { model.phase == .idle }
        #expect(harness.pasted == ["hello from the fixture"])
    }

    @Test func microphoneLevelsCreateIndependentWaveBarsAndResetBetweenSessions() async throws {
        let harness = RecordingHarness()
        let model = NativeRecordingModel(runtime: harness.runtime())
        defer { model.close(); harness.clean() }
        await model.start()
        let oldMeter = try #require(harness.meter)
        let input = [0.1, 0.7, 0.2, 0.9, 0.3, 0.6, 0.15, 0.8, 0.4, 0.05, 0.5, 0.25]
        for level in input {
            let count = harness.waveforms.count
            oldMeter(level)
            try await eventually { harness.waveforms.count == count + 1 }
        }
        let wave = try #require(harness.waveforms.last)
        #expect(Set(wave).count > 6, "Voice dynamics must not be copied identically to every bar")
        #expect(wave == input, "Bars must show real recent microphone levels, not a fabricated animation")
        for _ in 0..<12 {
            let count = harness.waveforms.count
            oldMeter(0)
            try await eventually { harness.waveforms.count == count + 1 }
        }
        #expect(harness.waveforms.last == Array(repeating: 0.0, count: 12))
        model.cancel()
        await model.start()
        let meter = try #require(harness.meter)
        let count = harness.waveforms.count
        oldMeter(1) // Cancelled session must not animate the new recording.
        meter(0.4)
        try await eventually { harness.waveforms.count >= count + 1 }
        #expect(harness.waveforms.count == count + 1)
        #expect(harness.waveforms.last == Array(repeating: 0.0, count: 11) + [0.4])
        model.cancel()
    }

    @Test func skipDuringRecognitionWaitsForCompleteTextAndLateRecognitionCannotPaste() async throws {
        let harness = RecordingHarness()
        harness.delayRecognition = true
        let model = NativeRecordingModel(runtime: harness.runtime())
        defer { model.cancel(); harness.clean() }
        await model.start(automaticallyPaste: true); model.stop()
        try await eventually { !harness.recognitionPending.isEmpty }
        model.skip()
        #expect(model.phase == .transcribing && harness.pasted.isEmpty)
        harness.releaseRecognition("Complete recognized sentence")
        try await eventually { model.phase == .idle }
        #expect(harness.pasted == ["Complete recognized sentence"])
        #expect(harness.pending.isEmpty)
        await model.start(automaticallyPaste: true); model.stop()
        try await eventually { !harness.recognitionPending.isEmpty }
        model.cancel()
        await model.start(automaticallyPaste: true)
        harness.releaseRecognition("Old recognition")
        await Task.yield()
        #expect(model.phase == .listening)
        #expect(harness.pasted == ["Complete recognized sentence"])
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock(), deadline = ContinuousClock.now + .seconds(5)
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
        try #require(condition())
    }

    @Test func pastedAppearsOnlyAfterTheTextLandsAndNeverOverANewerState() async throws {
        for next in ["land", "record", "cancel", "close"] {
            let harness = RecordingHarness()
            var runtime = harness.runtime()
            var landing: CheckedContinuation<Void, Never>?
            runtime.polish = { $0 }
            runtime.waitForPaste = { await withCheckedContinuation { landing = $0 } }
            let model = NativeRecordingModel(runtime: runtime)
            defer { model.cancel(); harness.clean() }
            await model.start(automaticallyPaste: true); model.stop()
            try await eventually { landing != nil }
            #expect(harness.pasted.count == 1 && harness.presentations.last == "processing")
            let expected: String
            switch next {
            case "record": await model.start(automaticallyPaste: true); expected = "recording"
            case "cancel": model.cancel(); expected = "hidden"
            case "close": model.close(); expected = "hidden"
            default: expected = "pasted"
            }
            landing?.resume()
            try await eventually { harness.presentations.last == expected }
            try await Task.sleep(for: .milliseconds(30))
            #expect(harness.presentations.last == expected)
            #expect(harness.presentations.contains("pasted") == (next == "land"))
        }
    }

    @Test func pasteDoesNotWaitForTheFinalSave() async throws {
        let harness = RecordingHarness()
        var runtime = harness.runtime()
        var savedAtPaste: Bool?
        runtime.polish = { $0 }
        runtime.paste = { [root = harness.root] text in
            let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            savedAtPaste = folders.contains { FileManager.default.fileExists(atPath: $0.appendingPathComponent("transcript.txt").path) }
            harness.pasted.append(text); return true
        }
        let model = NativeRecordingModel(runtime: runtime)
        defer { model.cancel(); harness.clean() }
        await model.start(automaticallyPaste: true); model.stop()
        try await eventually { !harness.pasted.isEmpty }
        #expect(savedAtPaste == false)
        let history = NativeHistory(root: harness.root)
        for _ in 0..<200 where try await history.records().first?.completed != true { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try await history.records().map(\.completed) == [true])
        #expect(model.error == nil)
    }

    @Test func cancelWhilePolishingPastesNothingAndRejectsTheLateResult() async throws {
        let harness = RecordingHarness()
        let model = NativeRecordingModel(runtime: harness.runtime())
        defer { model.cancel(); harness.clean() }
        await model.start(automaticallyPaste: true); model.stop()
        try await eventually { !harness.pending.isEmpty }
        #expect(model.phase == .polishing)
        model.cancel()
        #expect(model.phase == .idle && model.error == nil)
        #expect(harness.retainedModels.isEmpty && harness.presentations.last == "hidden")
        harness.release("Late polishing must not paste")
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.pasted.isEmpty && model.phase == .idle && model.error == nil)
        // The next dictation still works normally.
        await model.start(automaticallyPaste: true); model.stop()
        try await eventually { !harness.pending.isEmpty }
        harness.release("Next dictation")
        try await eventually { model.phase == .idle }
        #expect(harness.pasted == ["Next dictation"])
    }

    @Test func actualControllerSkipsOnceAndRejectsLatePolishAcrossTwentyRestarts() async throws {
        let harness = RecordingHarness()
        let model = NativeRecordingModel(runtime: harness.runtime())
        defer { model.cancel(); harness.clean() }
        for pass in 1...20 {
            await model.start(automaticallyPaste: true)
            #expect(model.phase == .listening)
            #expect(harness.retainedModels.count == 1)
            model.cancel()
            #expect(model.phase == .idle)
            #expect(harness.retainedModels.isEmpty)
            await model.start(automaticallyPaste: true)
            #expect(model.phase == .listening)
            model.stop()
            try await eventually { !harness.pending.isEmpty }
            #expect(model.phase == .polishing)
            model.skip()
            model.skip()
            try await eventually { model.phase == .idle }
            #expect(harness.retainedModels.isEmpty)
            #expect(harness.pasted == Array(repeating: "hello from the fixture", count: pass))
            harness.release("Late polishing must not paste")
            await Task.yield()
            #expect(harness.pasted.count == pass)
        }
        let records = try await NativeHistory(root: harness.root).records()
        #expect(records.filter(\.completed).count == 20)
        #expect(harness.starts == 40 && harness.stops == 40)
    }

    @Test func cancelledPolishCannotFinishNewRecordingAndRejectedPasteStillSaves() async throws {
        let harness = RecordingHarness()
        let model = NativeRecordingModel(runtime: harness.runtime())
        defer { model.cancel(); harness.clean() }
        await model.start(automaticallyPaste: true); model.stop()
        try await eventually { !harness.pending.isEmpty }
        model.cancel()
        await model.start(automaticallyPaste: true)
        harness.release("Cancelled result")
        await Task.yield()
        #expect(model.phase == .listening && harness.pasted.isEmpty)
        model.stop()
        try await eventually { !harness.pending.isEmpty }
        harness.acceptsPaste = false
        harness.release("Clean final text")
        try await eventually { model.phase == .idle }
        #expect(harness.pasted == ["Clean final text"])
        #expect(harness.presentations.last == "hidden")
        #expect(model.text == "Clean final text")
        let records = try await NativeHistory(root: harness.root).records()
        #expect(records.filter(\.completed).map(\.text) == ["Clean final text"])
    }

    @Test func recognitionFailureRetainsAudioAndAllowsNextRecording() async throws {
        let harness = RecordingHarness()
        let model = NativeRecordingModel(runtime: harness.runtime())
        defer { model.cancel(); harness.clean() }
        harness.failRecognition = true
        await model.start(automaticallyPaste: true); model.stop()
        try await eventually { model.phase == .idle }
        #expect(model.error != nil && harness.pasted.isEmpty)
        #expect(harness.retainedModels.isEmpty)
        #expect(FileManager.default.fileExists(atPath: try #require(model.recordingURL).path))
        harness.failRecognition = false
        await model.start(automaticallyPaste: true)
        #expect(model.phase == .listening)
    }
}

private actor PolishCalls {
    var texts: [String] = []
    func record(_ text: String) { texts.append(text) }
}
