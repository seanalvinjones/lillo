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

// Only borrow the Emoji action. Do not change Dictation, input sources,
// or a choice the user made after Lillo started.
struct GlobeOverride {
    var read: () -> Int32?
    var write: (Int32) -> Void
    var owned: Bool
    var remember: (Bool) -> Void

    mutating func setEnabled(_ enabled: Bool) {
        guard let current = read() else { return }
        if owned && current != 0 { owned = false; remember(false) }
        if enabled && current == 2 {
            remember(true)
            write(0)
            owned = read() == 0
            if !owned { remember(false) }
        } else if !enabled && owned && current == 0 {
            write(2)
            if read() == 2 { owned = false; remember(false) }
        }
    }

    static func live() -> GlobeOverride? {
        // Resolve at runtime so a missing macOS API leaves Fn handling intact.
        guard let lib = dlopen("/System/Library/Frameworks/Carbon.framework/Carbon", RTLD_LAZY),
              let getter = dlsym(lib, "TISGetFnUsageType"),
              let setter = dlsym(lib, "TISUpdateFnUsageType") else { return nil }
        let get = unsafeBitCast(getter, to: (@convention(c) () -> Int32).self)
        let set = unsafeBitCast(setter, to: (@convention(c) (Int32) -> Void).self)
        let key = "nativeBorrowedEmojiAction"
        let defaults = UserDefaults.standard
        return GlobeOverride(read: {
            let domain = "com.apple.HIToolbox" as CFString
            CFPreferencesAppSynchronize(domain)
            let stored = CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, domain) as? NSNumber
            return stored?.int32Value ?? get()
        }, write: { set($0) }, owned: defaults.bool(forKey: key), remember: {
            defaults.set($0, forKey: key)
            defaults.synchronize()
        })
    }
}

@MainActor
final class NativeShortcuts {
    private var globeOverride: GlobeOverride?
    private var globeDeadline: TimeInterval = 0
    private var globeDown = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var hold = HoldShortcut(Shortcut("fn")!)
    private var gesture = DictationGesture(quickTapDuration: 0.38, doubleTapInterval: max(0.5, NSEvent.doubleClickInterval))
    private var releaseWork: Task<Void, Never>?
    var holdToTalk: Bool {
        get { gesture.holdToTalk }
        set { gesture.holdToTalk = newValue }
    }
    var skip = Shortcut("fn+home")!
    var cancel = Shortcut("escape")!
    var meeting = Shortcut("option+shift+m")!
    var onMeeting: () -> Void = {}
    var onCopy: (NativeCopyCommands.Kind) -> Void = { _ in }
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
        guard let tap = CGEvent.tapCreate(tap: binding.key == nil && binding.modifiers == .fn ? .cghidEventTap : .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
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
        if eventTapActive {
            if globeOverride == nil { globeOverride = GlobeOverride.live() }
            globeOverride?.setEnabled(binding.key == nil && binding.modifiers == .fn)
        }
    }

    func disable() {
        globeOverride?.setEnabled(false)
        globeDown = false
        globeDeadline = 0
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil; hold.reset(); resetRecordingIntent()
    }

    func recoverShortcutTap(timeout: Bool, restored: Bool) {
        hold.reset()
        if timeout && restored && gesture.latched { return }
        let wasRecording = gesture.active
        resetRecordingIntent()
        if wasRecording { onStop() }
    }

    func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            recoverShortcutTap(timeout: type == .tapDisabledByTimeout, restored: eventTapActive)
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
        if type == .keyDown, mods == [.command, .option, .shift], let key,
           (key == 2 || key == 46), !hold.shortcut.matches(key: key, modifiers: mods) {
            if !repeated { onCopy(key == 2 ? .dictation : .meeting) }
            return true
        }
        // Only the physical Globe key owns this gesture. Navigation keys
        // can carry the Fn flag and other modifiers can change while held.
        if hold.shortcut.key == nil, hold.shortcut.modifiers == .fn {
            // Apple keyboards can send a separate Globe down/up after Fn.
            // Consume that pair only for an Fn gesture we actually handled.
            let now = ProcessInfo.processInfo.systemUptime
            if key == 179 {
                if type == .keyDown && now <= globeDeadline { globeDown = true }
                guard globeDown else { return false }
                if type == .keyUp { globeDown = false; globeDeadline = 0 }
                return true
            }
            guard event.getIntegerValueField(.keyboardEventKeycode) == 63 else { return false }
            let pressed = type == .flagsChanged ? mods.contains(.fn) : type == .keyDown
            guard hold.held || (pressed && mods.subtracting(.fn).isEmpty) else { return false }
            globeDeadline = now + 0.5
            if let action = hold.update(key: nil, down: pressed, modifiers: pressed ? .fn : []) {
                recordingGesture(action)
            }
            return true
        }
        switch hold.update(key: key, down: down, modifiers: mods, repeatKey: repeated) {
        case .start: recordingGesture(.start); return true
        case .stop: recordingGesture(.stop); return true
        case nil: return repeated && hold.held && hold.shortcut.matches(key: key, modifiers: mods)
        }
    }
}
