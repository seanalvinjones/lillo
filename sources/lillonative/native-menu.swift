import SwiftUI
import LilloOverlay
import Combine
import LilloCore

enum NativeShortcutStartup {
    static var isPreview: Bool { Bundle.main.bundleIdentifier != "ca.theliminals.lillo.portfolio" }
    static func shouldRestore(bundleID: String?, setupComplete: Bool, preference: Bool?,
                              permissionsReady: Bool, conflictingApp: Bool) -> Bool {
        bundleID == "ca.theliminals.lillo.portfolio" && setupComplete && preference != false
            && permissionsReady && !conflictingApp
    }
}

/// Do asynchronous cleanup outside AppKit's terminateLater modal loop. A quit
/// initiated by a MainActor CLI task can otherwise retain that executor while
/// the modal loop waits for another MainActor task to reply.
@MainActor
final class NativeTerminationCoordinator {
    private var finishing = false
    private var ready = false
    private var work: Task<Void, Never>?
    func request(cleanup: @escaping @MainActor () async -> Void,
                 terminate: @escaping @MainActor () -> Void) -> NSApplication.TerminateReply {
        if ready { return .terminateNow }
        guard !finishing else { return .terminateCancel }
        finishing = true
        work = Task { @MainActor in
            await cleanup()
            ready = true
            terminate()
            work = nil
        }
        return .terminateCancel
    }
}

@MainActor
final class NativeAppDelegate: NSObject, NSApplicationDelegate {
    private let termination = NativeTerminationCoordinator()
    private let callPrompt = CallPrompt()
    private var meetingIndicator: AnyCancellable?
    private let control = NativeControlHost()
    private var retentionWork: Task<Void, Never>?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NativeAppearance.shared.applyIcon()
        NativeAudioSettings.shared.startMonitoring()
        callPrompt.start()
        retentionWork = Task { @MainActor in
            while !Task.isCancelled {
                await NativeHistoryRetentionSettings.shared.cleanIfIdle()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        do { try control.start() }
        catch { NSLog("Lillo native controls unavailable: %@", error.localizedDescription) }
        let defaults = UserDefaults.standard
        if !NativeAppConflict.isRunning && NSRunningApplication.runningApplications(withBundleIdentifier: "ca.theliminals.lillo").isEmpty {
            let recording = NativeRecordingModel.shared
            recording.showIdleLill()
            let meetings = NativeMeetingModel.shared
            meetingIndicator = meetings.$activeID.map { $0 != nil }.removeDuplicates().sink {
                lilloSetMeetingActive($0)
            }
            lilloSetActions(dictate: {
                Task { @MainActor in
                    guard recording.phase == .idle, !recording.isStarting else { return }
                    await recording.start(automaticallyPaste: true)
                }
            }, meeting: {
                Task { @MainActor in await meetings.toggle() }
            })
        }
        if NativeShortcutStartup.shouldRestore(bundleID: Bundle.main.bundleIdentifier,
            setupComplete: defaults.bool(forKey: "nativeSetupComplete"),
            preference: defaults.object(forKey: "nativeShortcutsEnabled") as? Bool,
            permissionsReady: NativePermissionSnapshot.current().dictationReady,
            conflictingApp: NativeAppConflict.isRunning) {
            NativeRecordingModel.shared.toggleShortcuts()
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NativeMainWindowPresenter.shared.show()
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        termination.request(cleanup: { [self] in
            retentionWork?.cancel(); retentionWork = nil
            control.stop()
            NativeVocabularyCapture.shared.cancel()
            await NativeVocabularyCapture.shared.wait()
            NativeRecordingModel.shared.cancel()
            await control.shutdown()
            await NativeHistoryRetry.shared.shutdown()
            await NativeModelSettings.shared.shutdown()
            await NativeMeetingModel.shared.shutdown()
            await NativeRecordingModel.shared.shutdown()
        }, terminate: { sender.terminate(nil) })
    }
    func applicationWillTerminate(_ notification: Notification) { NativeAudioSettings.shared.stopMonitoring(); callPrompt.stop(); control.stop(); NativeRecordingModel.shared.close() }
}

struct NativeMenu: View {
    @ObservedObject private var audio = NativeAudioSettings.shared
    @ObservedObject private var model = NativeRecordingModel.shared
    @ObservedObject private var models = NativeModelSettings.shared
    @ObservedObject private var meetings = NativeMeetingModel.shared
    var body: some View {
        Button("Open Lillo") { NativeMainWindowPresenter.shared.show() }
        SettingsLink { Text("Settings…") }
        Menu("Microphone") {
            ForEach(audio.inputOptions, id: \.0) { choice in
                Button { audio.selection = choice.0 } label: {
                    if audio.selection == choice.0 { Label(choice.1, systemImage: "checkmark") }
                    else { Text(choice.1) }
                }
            }
            if !audio.observingInputs {
                Divider()
                Button("Refresh Devices") { audio.refresh() }
            }
        }
        Menu("AI Model") {
            ForEach(NativeEngines.Model.approved) { choice in
                Button { Task { await models.select(choice) } } label: {
                    if models.selected == choice { Label(choice.label, systemImage: "checkmark") }
                    else { Text(choice.label) }
                }
            }
        }.disabled(models.preparing != nil)
        Divider()
        Button("Copy Last Dictation") {
            Task {
                do { try await NativeCopyCommands.shared.copy(.dictation) }
                catch { model.error = error.localizedDescription }
            }
        }.keyboardShortcut("d", modifiers: [.command, .option, .shift])
        Button("Copy Last Meeting") {
            Task {
                do { try await NativeCopyCommands.shared.copy(.meeting) }
                catch { meetings.error = error.localizedDescription }
            }
        }.keyboardShortcut("m", modifiers: [.command, .option, .shift])
        Divider()
        Button("Quit Lillo") { NSApp.terminate(nil) }
    }
}
