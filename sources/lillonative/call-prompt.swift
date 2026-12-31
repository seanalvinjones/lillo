import AppKit
import CoreAudio
import SwiftUI

enum CallAudio {
    static func name(_ bundle: String) -> String? {
        let apps = [("us.zoom.xos", "Zoom"), ("com.microsoft.teams2", "Teams"),
                    ("com.microsoft.teams", "Teams"), ("com.apple.facetime", "FaceTime"),
                    ("com.tinyspeck.slackmacgap", "Slack"), ("com.hnc.discord", "Discord"),
                    ("com.google.chrome", "Chrome"), ("com.apple.safari", "Safari"),
                    ("org.mozilla.firefox", "Firefox"), ("com.microsoft.edgemac", "Edge"),
                    ("company.thebrowser.browser", "Arc"), ("com.cisco.webexmeetingsapp", "Webex")]
        let id = bundle.lowercased()
        return apps.first { id == $0.0 || id.hasPrefix($0.0 + ".") }?.1
    }

    static func active() -> Set<String>? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        guard size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / 4)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return nil }
        var names = Set<String>()
        for id in ids where id != 0 {
            address.mSelector = kAudioProcessPropertyIsRunningInput
            var input: UInt32 = 0
            size = 4
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &input) == noErr, input != 0 else { continue }
            address.mSelector = kAudioProcessPropertyBundleID
            var raw: Unmanaged<CFString>?
            size = UInt32(MemoryLayout.size(ofValue: raw))
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &raw) == noErr,
                  let bundle = raw?.takeRetainedValue() as String?, let label = name(bundle) else { continue }
            names.insert(label)
        }
        return names
    }
}

struct CallGate {
    private var candidate: String?
    private var offered = false
    private var quiet = 0
    mutating func sample(_ apps: Set<String>, busy: Bool) -> String? {
        guard let app = apps.sorted().first else {
            quiet += 1
            if quiet >= 3 { candidate = nil; offered = false }
            return nil
        }
        quiet = 0
        if busy { offered = true }
        defer { candidate = app }
        guard !offered, candidate == app else { return nil }
        offered = true
        return app
    }
}

@MainActor final class CallPrompt {
    private var panel: NSPanel?
    private var work: Task<Void, Never>?
    private var gate = CallGate()
    private var offeredApp: String?
    private var deadline = Date.distantPast
    private var enabled: Bool { UserDefaults.standard.object(forKey: "promptForMeetings") as? Bool ?? true }
    private var busy: Bool {
        let model = NativeMeetingModel.shared
        return model.activeID != nil || model.starting || model.stopping || NativeRecordingModel.shared.phase != .idle
    }
    func start() {
        guard work == nil, !NativeShortcutStartup.isPreview else { return }
        work = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4), tolerance: .seconds(1)) } catch { return }
                guard let self else { return }
                guard enabled else {
                    dismiss(); gate = CallGate(); continue
                }
                if offeredApp != nil, busy || Date() >= deadline { dismiss() }
                guard let apps = await Task.detached(priority: .utility, operation: { CallAudio.active() }).value,
                      !Task.isCancelled else { continue }
                if let offeredApp, busy || !apps.contains(offeredApp) || Date() >= deadline { dismiss() }
                if let app = gate.sample(apps, busy: busy) { show(app) }
            }
        }
    }
    func stop() { work?.cancel(); work = nil; dismiss() }
    private func dismiss() { panel?.orderOut(nil); panel = nil; offeredApp = nil }
    private func show(_ app: String) {
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let panel = NSPanel(contentRect: NSRect(x: screen.maxX - 360, y: screen.maxY - 176, width: 340, height: 156),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.level = .floating; panel.hidesOnDeactivate = false; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let scheme = NativeAppearance.shared.theme.scheme ?? (NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? ColorScheme.dark : .light)
        panel.contentView = NSHostingView(rootView: VStack(alignment: .leading, spacing: 10) {
            Label("Record this meeting?", systemImage: "waveform").font(NativeTypography.body(15))
            Text("\(app) is using your microphone. Get everyone’s permission before recording.").font(NativeTypography.detail).foregroundStyle(.lilloSecondary)
            HStack {
                Button("Dismiss") { [weak self] in self?.dismiss() }.buttonStyle(NativeControlButtonStyle())
                Button("Start recording") { [weak self] in
                    guard let self, self.offeredApp == app else { return }
                    self.dismiss()
                    guard self.enabled, !self.busy else { return }
                    Task { await NativeMeetingModel.shared.start() }
                }.buttonStyle(NativeControlButtonStyle(primary: true))
            }
        }.padding(18).frame(width: 340, height: 156).foregroundStyle(NativePalette.text(scheme))
            .background(NativePalette.surface(scheme), in: RoundedRectangle(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(NativePalette.line(scheme)) }
            .environment(\.colorScheme, scheme))
        self.panel = panel; offeredApp = app; deadline = Date().addingTimeInterval(35)
        panel.orderFrontRegardless()
    }
}
