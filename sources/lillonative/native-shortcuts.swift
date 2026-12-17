import AppKit
import ApplicationServices
import LilloCore

enum NativeAppConflict {
    static func containsOtherProcess(_ processIDs: [pid_t], currentPID: pid_t) -> Bool {
        processIDs.contains { $0 != currentPID }
    }

    @MainActor static var isRunning: Bool {
        let identities = Set(["ca.theliminals.lillo.portfolio", Bundle.main.bundleIdentifier].compactMap { $0 })
        let processes = identities.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).map(\.processIdentifier)
        }
        return containsOtherProcess(processes, currentPID: ProcessInfo.processInfo.processIdentifier)
    }
}

@MainActor
final class NativeShortcuts {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var hold = HoldShortcut(Shortcut("fn")!)
    private var gesture = DictationGesture(doubleTapInterval: NSEvent.doubleClickInterval)
    private var releaseWork: Task<Void, Never>?
    var holdToTalk: Bool {
        get { gesture.holdToTalk }
        set { gesture.holdToTalk = newValue }
    }
    var skip = Shortcut("fn+home")!
    var cancel = Shortcut("escape")!
    var meeting = Shortcut("option+shift+m")!
    var onMeeting: () -> Void = {}
    var onStart: () -> Void = {}
    var onStop: () -> Void = {}
    var onSkip: () -> Bool = { false }
    var onCancel: () -> Bool = { false }
    var recordingRequested: Bool { gesture.active }
    var eventTapActive: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
    private(set) var dictationTransitions: UInt64 = 0

    func resetRecordingIntent() {
        releaseWork?.cancel(); releaseWork = nil; gesture.reset()
    }

    private func dispatch(_ action: HoldShortcut.Action?) {
        switch action {
        case .start: onStart()
        case .stop: onStop()
        case nil: break
        }
    }

    private func recordingGesture(_ action: HoldShortcut.Action) {
        dictationTransitions &+= 1
        releaseWork?.cancel(); releaseWork = nil
        let now = ProcessInfo.processInfo.systemUptime
        dispatch(action == .start ? gesture.press(at: now) : gesture.release(at: now))
        guard let deadline = gesture.releaseDeadline else { return }
        releaseWork = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, deadline - ProcessInfo.processInfo.systemUptime))) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            self.dispatch(self.gesture.advance(to: ProcessInfo.processInfo.systemUptime))
        }
    }

    func enable(binding: Shortcut) throws {
        guard tap == nil else { return }
        guard !NativeAppConflict.isRunning else {
            throw NSError(domain: "Lillo", code: 1, userInfo: [NSLocalizedDescriptionKey:"Quit the current Lillo app before enabling native shortcuts so only one app records."])
        }
        hold = HoldShortcut(binding)
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(mask), callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                // Installed on the main run loop; no polling or foreign-thread state mutation.
                let handled = MainActor.assumeIsolated {
                    Unmanaged<NativeShortcuts>.fromOpaque(context).takeUnretainedValue().receive(type, event)
                }
                return handled ? nil : Unmanaged.passUnretained(event)
            }, userInfo: context) else {
            throw NSError(domain:"Lillo", code:2, userInfo:[NSLocalizedDescriptionKey:"Enable Accessibility and Input Monitoring for Lillo Native Preview in System Settings, then try again."])
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func disable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil; hold.reset(); resetRecordingIntent()
    }

    func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let wasRecording = gesture.active
            hold.reset(); resetRecordingIntent()
            if wasRecording { onStop() }
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        let flags = event.flags
        var mods: Shortcut.Modifiers = []
        if flags.contains(.maskCommand) { mods.insert(.command) }
        if flags.contains(.maskAlternate) { mods.insert(.option) }
        if flags.contains(.maskControl) { mods.insert(.control) }
        if flags.contains(.maskShift) { mods.insert(.shift) }
        if flags.contains(.maskSecondaryFn) { mods.insert(.fn) }
        let key: UInt16? = type == .flagsChanged ? nil : UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let down = type == .keyDown || (type == .flagsChanged && mods.isSuperset(of: hold.shortcut.modifiers))
        let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if type == .keyDown, !repeated {
            if meeting.matches(key: key, modifiers: mods) { onMeeting(); return true }
            if skip.matches(key: key, modifiers: mods), onSkip() { return true }
            if cancel.matches(key: key, modifiers: mods), onCancel() { return true }
        }
        switch hold.update(key: key, down: down, modifiers: mods, repeatKey: repeated) {
        case .start: recordingGesture(.start); return true
        case .stop: recordingGesture(.stop); return true
        case nil: return repeated && hold.held && hold.shortcut.matches(key: key, modifiers: mods)
        }
    }
}
