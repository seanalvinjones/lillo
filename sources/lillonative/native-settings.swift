import SwiftUI
import AVFoundation
import ApplicationServices
import LilloCore
import LilloOverlay

@MainActor
final class NativeAppearance: ObservableObject {
    enum LillControl: String, CaseIterable, Identifiable {
        case width, recordingHeight = "recording_height", processingHeight = "processing_height"
        case blur, glassFill = "glass_fill_opacity", rimHighlight = "rim_highlight_opacity"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .width: "Width"
            case .recordingHeight: "Listening height"
            case .processingHeight: "Polishing height"
            case .blur: "Background blur"
            case .glassFill: "Glass fill"
            case .rimHighlight: "Border highlight"
            }
        }
        var range: ClosedRange<Double> {
            switch self {
            case .width: 72...120
            case .recordingHeight: 32...48
            case .processingHeight: 24...40
            case .blur: 0...40
            case .glassFill: 0...0.2
            case .rimHighlight: 0...1
            }
        }
        var fallback: Double {
            switch self {
            case .width: 85
            case .recordingHeight: 46
            case .processingHeight: 40
            case .blur: 30
            case .glassFill: 0.08
            case .rimHighlight: 0.7
            }
        }
    }
    enum Theme: String, CaseIterable, Identifiable {
        case system = "System", cream = "Cream", dark = "Dark"
        var id: Self { self }
        var scheme: ColorScheme? { self == .system ? nil : self == .dark ? .dark : .light }
    }
    static let shared = NativeAppearance()
    private let defaults: UserDefaults
    private var systemAppearanceObservation: NSKeyValueObservation?
    @Published private(set) var systemScheme: ColorScheme = .light
    var colorScheme: ColorScheme { theme.scheme ?? systemScheme }
    func updateSystemAppearance(_ appearance: NSAppearance) {
        systemScheme = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }
    @Published var theme: Theme { didSet { defaults.set(theme.rawValue, forKey: "nativeTheme") } }
    @Published var appIconTheme: String { didSet { defaults.set(appIconTheme, forKey: "nativeAppIconTheme"); applyIcon() } }
    func applyIcon() {
        if let image = NativeVisualAssets.image("lillo-icon-\(appIconTheme).png") { NSApplication.shared.applicationIconImage = image }
    }
    func resetLillStyle() {
        lillScale = 100
        lillOpacity = 40
        for control in LillControl.allCases {
            setLillPercent(control, (control.fallback - control.range.lowerBound) / (control.range.upperBound - control.range.lowerBound) * 100)
        }
    }
    @Published var windowOpacity: Double { didSet { defaults.set(windowOpacity, forKey: "nativeWindowOpacity") } }
    @Published var lillScale: Double {
        didSet { defaults.set(lillScale, forKey: "nativeLillScale") }
    }
    @Published var lillOpacity: Double { didSet { defaults.set(lillOpacity, forKey: "nativeLillOpacity") } }
    @Published private(set) var lillControls: [String: Double] { didSet { defaults.set(lillControls, forKey: "nativeLillControls") } }
    func lillPercent(_ control: LillControl) -> Double { lillControls[control.rawValue] ?? 50 }
    func lillValue(_ control: LillControl) -> Double {
        control.range.lowerBound + lillPercent(control) / 100 * (control.range.upperBound - control.range.lowerBound)
    }
    func setLillPercent(_ control: LillControl, _ value: Double) {
        guard value.isFinite else { return }
        lillControls[control.rawValue] = min(100, max(0, value.rounded()))
    }
    init(defaults: UserDefaults = .standard, directory: URL = LibraryStore.productionDirectory, legacyAppearanceRoot: URL? = nil, observeSystemAppearance: Bool = true) {
        self.defaults = defaults
        let savedScale = defaults.object(forKey: "nativeLillScale") as? Double ?? 100
        lillScale = savedScale.isFinite ? min(100, max(50, savedScale)) : 100
        appIconTheme = defaults.string(forKey: "nativeAppIconTheme") ?? "dark"
        let root = legacyAppearanceRoot ?? (directory == LibraryStore.productionDirectory ? LegacyAppearance.productionRoot : nil)
        let needsImport = defaults.string(forKey: "nativeTheme") == nil || defaults.object(forKey: "nativeWindowOpacity") == nil
        let legacy = needsImport ? root.map { LegacyAppearance.read(root: $0) } : nil
        let importedTheme: Theme = legacy?.theme == "light" ? .cream : legacy?.theme == "dark" ? .dark : .system
        theme = defaults.string(forKey: "nativeTheme").flatMap(Theme.init(rawValue:)) ?? importedTheme
        let savedOpacity = defaults.object(forKey: "nativeWindowOpacity") as? Double ?? legacy?.opacity ?? 88
        windowOpacity = savedOpacity.isFinite ? min(100, max(0, savedOpacity)) : 88
        var opacity = 40.0
        var importedStyle: [String: Double] = [:]
        if let data = try? Data(contentsOf: directory.appendingPathComponent("settings_store.json")),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let settings = object["settings"] as? [String: Any] ?? object
            importedStyle = settings["overlay_style"] as? [String: Double] ?? [:]
            opacity = (importedStyle["background_opacity"] ?? 0.4) * 100
        }
        let savedLillOpacity = defaults.object(forKey: "nativeLillOpacity") as? Double ?? opacity
        lillOpacity = savedLillOpacity.isFinite ? min(100, max(0, savedLillOpacity)) : 40
        let savedControls = defaults.dictionary(forKey: "nativeLillControls") as? [String: Double] ?? [:]
        lillControls = Dictionary(uniqueKeysWithValues: LillControl.allCases.map { control in
            let raw = importedStyle[control.rawValue] ?? control.fallback
            let finite = raw.isFinite ? raw : control.fallback
            let imported = (finite - control.range.lowerBound) / (control.range.upperBound - control.range.lowerBound) * 100
            let stored = savedControls[control.rawValue] ?? imported
            return (control.rawValue, min(100, max(0, stored.isFinite ? stored : imported)))
        })
        if observeSystemAppearance {
            updateSystemAppearance(NSApplication.shared.effectiveAppearance)
            systemAppearanceObservation = NSApplication.shared.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateSystemAppearance(NSApplication.shared.effectiveAppearance) }
            }
        }
    }
}

struct NativeDivider: View {
    static func stops(_ scheme: ColorScheme) -> [Gradient.Stop] {
        [.init(color: .clear, location: 0), .init(color: NativePalette.line(scheme), location: 0.18),
         .init(color: NativePalette.line(scheme), location: 0.82), .init(color: .clear, location: 1)]
    }
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Rectangle().fill(LinearGradient(stops: Self.stops(scheme), startPoint: .leading, endPoint: .trailing)).frame(height: 1)
    }
}

final class NativeWindowBackdrop: NSVisualEffectView {
    let tint = NSView()
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .underWindowBackground; blendingMode = .behindWindow; state = .active
        tint.wantsLayer = true
        tint.frame = bounds
        tint.autoresizingMask = [.width, .height]
        addSubview(tint)
    }
    required init?(coder: NSCoder) { nil }
}

struct NativeWindowMaterial: NSViewRepresentable {
    let opacity: Double
    let dark: Bool
    func makeNSView(context: Context) -> NativeWindowBackdrop {
        NativeWindowBackdrop(frame: .zero)
    }
    func updateNSView(_ view: NativeWindowBackdrop, context: Context) {
        let color = dark ? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: opacity / 100) : NSColor(srgbRed: 1, green: 248/255, blue: 244/255, alpha: opacity / 100)
        // Tint above the material; its own layer background is drawn beneath
        // AppKit's material and does not reliably control the visible colour.
        view.tint.layer?.backgroundColor = color.cgColor
        DispatchQueue.main.async { view.window?.isOpaque = false; view.window?.backgroundColor = .clear }
    }
}

struct NativeSettingsView: View {
    var page: NativePage? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var models = NativeModelSettings.shared
    @ObservedObject private var appearance = NativeAppearance.shared
    @ObservedObject private var recording = NativeRecordingModel.shared
    @AppStorage("meetingDisplayName") private var meetingName = ""
    @State private var microphone = false
    @State private var accessibility = false
    @State private var input = false
    @State private var screenAudio = false
    @State private var checking = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if page == nil || page == .advanced {
                NativeStartupSettingsView()
                NativeOutputSettingsView()
                NativeSettingsGroup(title: "Transcription") {
                    NativeStreamingSetting()
                    NativeDivider()
                    NativeWritingSettingsView(expanded: true, vocabularyOnly: true).padding(16)
                    NativeDivider()
                    NativeTrailingSpaceSetting()
                }
                NativeHistoryRetentionView()
                }
                if page == nil || page == .models {
                NativeModelCatalog(models: models)
                }
                if page == nil || page == .polishing {
                NativeWritingSettingsView()
                NativeDivider()
                }
                if page == nil || page == .general {
                NativeSettingsGroup(title: "Dictation Shortcuts", description: "Choose your shortcut and how you want to record. Your text is sent to the app you are using.") {
                    shortcutField("Dictation shortcut", description: "Use this shortcut to record. The hold-to-talk setting below controls how it starts and stops.", text: recording.shortcutLabel, target: .dictation)
                    NativeDivider()
                    NativeSettingRow(title: "Hold to talk", description: recording.holdToTalk ? "Hold your dictation shortcut and speak. Release to finish, or double-tap for hands-free recording and press again to finish." : "Press your dictation shortcut once to start recording. Press it again to finish.") {
                        Toggle("Hold to talk", isOn: $recording.holdToTalk).labelsHidden()
                            .toggleStyle(NativeToggleStyle(showsLabel: false)).fixedSize()
                    }
                    NativeDivider()
                    shortcutField("Skip polishing", description: "Stop polishing and paste the available text immediately. Active only while processing.", text: recording.skipShortcutLabel, target: .skip)
                    if !recording.holdToTalk {
                        NativeDivider()
                        shortcutField("Cancel shortcut", description: "Cancel the current dictation without pasting.", text: recording.cancelShortcutLabel, target: .cancel)
                    }
                }
                NativeSettingsGroup(title: "Meetings") {
                        NativeSettingRow(title: "Your name", description: "How should Lillo label your microphone in transcripts?") {
                            TextField("Me", text: $meetingName)
                                .textFieldStyle(.plain).multilineTextAlignment(.leading)
                                .padding(.horizontal, 12).frame(width: 160, height: 34)
                                .overlay { Capsule().strokeBorder(NativePalette.line(scheme)).allowsHitTesting(false) }
                                .accessibilityLabel("Your name in meeting transcripts")
                        }
                        NativeDivider()
                    shortcutField("Start or stop a meeting", description: "Press once to start recording and again to stop.", text: recording.meetingShortcutLabel, target: .meeting)
                }
                if !recording.shortcutsEnabled && recording.editingShortcut == nil {
                    Button("Enable shortcuts") { recording.toggleShortcuts() }
                }
                if NativeShortcutStartup.isPreview {
                    Text("Shortcuts are enabled explicitly in this preview to avoid competing with your installed app.").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                }
                if let error = recording.error { Text(error).font(NativeTypography.detail).foregroundStyle(.red) }
                NativeDivider()
                }
                if page == nil || page == .appearance {
                NativeSettingsGroup(title: "App Appearance") {
                    NativeSettingRow(title: "Color theme", description: "Choose a warm cream window or the original dark look. Recording pill controls stay separate.") {
                        NativeChoice(title: "Color theme", selection: $appearance.theme, options: NativeAppearance.Theme.allCases.map { ($0, $0.rawValue) })
                    }
                    if scheme == .dark {
                    NativeDivider()
                    NativePercentageRow(title: "Window opacity", value: $appearance.windowOpacity).padding(.horizontal, 16)
                    }
                }
                NativeSettingsGroup(title: "App Icon", description: "Choose the icon shown in your Dock.") {
                    HStack(spacing: 12) {
                        ForEach(["light", "dark"], id: \.self) { icon in
                            Button { appearance.appIconTheme = icon } label: {
                                VStack(spacing: 8) {
                                    if let image = NativeVisualAssets.image("lillo-icon-\(icon).png") {
                                        Image(nsImage: image).resizable().frame(width: 64, height: 64)
                                    }
                                    Text(icon.capitalized).font(NativeTypography.detail)
                                }.padding(12).background(Color.primary.opacity(appearance.appIconTheme == icon ? 0.03 : 0), in: RoundedRectangle(cornerRadius: 16))
                                    .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(appearance.appIconTheme == icon ? 0.25 : 0), lineWidth: 1) }
                            }.buttonStyle(NativePlainButtonStyle()).accessibilityLabel("\(icon.capitalized) app icon")
                                .accessibilityAddTraits(appearance.appIconTheme == icon ? .isSelected : [])
                        }
                        Spacer()
                    }.padding(16)
                }
                NativeLillAppearanceSettings(appearance: appearance)
                }
                if page == nil || page == .general {
                NativeSettingsGroup(title: "Permissions", description: "Review or re-enable the macOS access used for recording and pasting.") {
                    permission("Microphone", granted: microphone, pane: "Privacy_Microphone")
                    NativeDivider()
                    permission("Accessibility", granted: accessibility, pane: "Privacy_Accessibility")
                    NativeDivider()
                    permission("Input Monitoring", granted: input, pane: "Privacy_ListenEvent")
                    NativeDivider()
                    permission("System audio", granted: screenAudio, pane: "Privacy_ScreenCapture")
                }
                HStack { Spacer()
                    Button {
                        guard !checking else { return }
                        checking = true
                        Task {
                            check()
                            try? await Task.sleep(for: .milliseconds(350))
                            checking = false
                        }
                    } label: {
                        HStack(spacing: 7) {
                            if checking { ProgressView().controlSize(.mini) }
                            else { Image(systemName: "arrow.clockwise") }
                            Text(checking ? "Checking…" : "Check Again")
                        }
                    }.buttonStyle(NativeBorderlessButtonStyle()).disabled(checking).opacity(checking ? 0.52 : 1)
                        .animation(.easeOut(duration: 0.16), value: checking)
                }.padding(.top, -20)
                Text("macOS uses its screen-recording permission for system audio capture. Lillo saves audio tracks, not screen video.").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                }
                if page == nil || page == .general {
                    NativeAudioSettingsView()
                    if models.selected == .sensevoice { NativeRecognitionLanguageView() }
                }
            }.padding(.horizontal, 28).padding(.top, 56).padding(.bottom, 60).background(NativeScrollChrome())
        }.font(NativeTypography.body()).scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .preferredColorScheme(appearance.theme.scheme)
            .onAppear { check() }
            .onChange(of: appearance.lillScale) { _, _ in recording.refreshAppearance() }
            .onChange(of: appearance.lillOpacity) { _, _ in recording.refreshAppearance() }
            .onChange(of: appearance.lillControls) { _, _ in recording.refreshAppearance() }
    }
    private func shortcutField(_ title: String, description: String, text: String, target: NativeRecordingModel.ShortcutTarget) -> some View {
        NativeSettingRow(title: title, description: description) {
            NativeShortcutEditor(recording: recording, title: title, text: text, target: target)
        }
    }
    private func percentage(_ title: String, value: Binding<Double>) -> some View {
        NativePercentageRow(title: title, value: value)
    }
    private func permission(_ title: String, granted: Bool, pane: String) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle" : "circle").foregroundStyle(.lilloSecondary)
            Text(title)
            Text(granted ? "✓ Granted" : "Required").font(NativeTypography.body(10)).foregroundStyle(.lilloSecondary).padding(5)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 4))
            Spacer()
            Button("Manage") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
            }.buttonStyle(NativeBorderlessButtonStyle())
        }.padding(16).frame(minHeight: 72)
    }
    private func check() {
        let status = NativePermissionSnapshot.current()
        microphone = status.microphone
        accessibility = status.accessibility
        input = status.input
        screenAudio = status.systemAudio
    }
}

struct NativeLillAppearanceSettings: View {
    @ObservedObject var appearance: NativeAppearance
    @ObservedObject private var recording = NativeRecordingModel.shared
    @State private var phase = "recording"
    @StateObject private var floating = NativeFloatingPreview()
    @ObservedObject private var placement = NativeOverlayPlacement.shared
    private var defaultPoint: CGPoint {
        placement.point ?? CGPoint(x: 0.5, y: NativeStartupSettings.shared.overlayPosition == .top ? 1 : 0)
    }
    private func positionBinding(_ axis: WritableKeyPath<CGPoint, CGFloat>) -> Binding<Double> {
        Binding(get: { defaultPoint[keyPath: axis] * 100 }, set: { percent in
            var next = defaultPoint
            next[keyPath: axis] = percent / 100
            placement.adjust(next)
        })
    }
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            GeometryReader { geometry in
                let scale = max(0.01, appearance.lillScale / 100)
                let scene = NativeVisualAssets.station
                ZStack {
                    Color.black
                    scene.resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    LilloAppearancePreview(phase: phase, width: appearance.lillValue(.width),
                        recordingHeight: appearance.lillValue(.recordingHeight), processingHeight: appearance.lillValue(.processingHeight),
                        backgroundOpacity: appearance.lillOpacity / 100, blur: appearance.lillValue(.blur),
                        glassFillOpacity: appearance.lillValue(.glassFill), rimHighlightOpacity: appearance.lillValue(.rimHighlight),
                        scene: scene, sceneSize: CGSize(width: geometry.size.width / scale, height: geometry.size.height / scale))
                        .scaleEffect(scale)
                }.frame(width: geometry.size.width, height: geometry.size.height)
            }.frame(height: 300).clipShape(RoundedRectangle(cornerRadius: 18))
            HStack(spacing: 0) {
                phaseButton("Listening", value: "recording")
                phaseButton("Polishing", value: "processing")
                phaseButton("Pasted", value: "pasted")
                Button { floating.phase = phase; floating.toggle(appearance: appearance) } label: {
                    Text(floating.visible ? "Hide preview" : "Float the Lill").font(NativeTypography.body(12)).padding(.horizontal, 14).padding(.vertical, 10)
                        .background(NativePalette.text(scheme).opacity(floating.visible ? 0.06 : 0))
                }.buttonStyle(NativePlainButtonStyle()).accessibilityAddTraits(floating.visible ? .isSelected : [])
            }.clipShape(Capsule())
                .overlay { Capsule().strokeBorder(NativePalette.line(scheme), lineWidth: 1) }
            .help("Float the Lill opens a draggable preview without recording.")
            if floating.visible || floating.blocked {
                Text(floating.visible ? "Drag the floating preview to move it. The microphone is off for this preview." : "Finish dictation to open the floating preview.")
                    .font(NativeTypography.caption).foregroundStyle(.lilloSecondary).padding(.top, -14)
            }
            NativeSettingsGroup(title: "Dictation Box") {
                NativeSettingRow(title: "Show dictation box", description: "See your words above the Lill as you speak.") {
                    Toggle("Show dictation box", isOn: $recording.showDictationPreview).labelsHidden()
                        .toggleStyle(NativeToggleStyle(showsLabel: false)).fixedSize()
                        .disabled(recording.phase != .idle || recording.isStarting)
                }
            }
            NativeSettingsGroup(title: "Size", description: "Scale the entire Lill, including text, controls and live words.") {
                NativePercentageRow(title: "Overall size", value: $appearance.lillScale, range: 50...100)
                    .padding(.horizontal, 16)
            }
            NativeSettingsGroup(title: "Default Position", description: "Move the Lill on every display. Vertical runs from bottom to top. Dragging the Lill also saves its position.") {
                percentage("Horizontal", value: positionBinding(\.x))
                NativeDivider()
                percentage("Vertical", value: positionBinding(\.y))
            }
            Button("Recenter Lill", systemImage: "arrow.counterclockwise") { placement.resetDefault() }
                .buttonStyle(NativeBorderlessButtonStyle()).frame(maxWidth: .infinity, alignment: .leading).padding(.top, -14)
            NativeSettingsGroup(title: "Shape", description: "Fine-tune the size of your recording pill.") {
                controls([.width, .recordingHeight, .processingHeight])
            }
            NativeSettingsGroup(title: "Glass", description: "Adjust the opacity, blur and highlights.") {
                percentage("Background opacity", value: Binding(get: { appearance.lillOpacity / 0.9 }, set: { appearance.lillOpacity = $0 * 0.9 }))
                NativeDivider()
                controls([.blur, .glassFill, .rimHighlight])
            }
            HStack { Button("Reset appearance", systemImage: "arrow.counterclockwise") { appearance.resetLillStyle() }.buttonStyle(NativeBorderlessButtonStyle()); Spacer() }.padding(.top, -14)
        }.font(NativeTypography.body())
            .onChange(of: phase) { _, phase in floating.phase = phase }
            .onChange(of: recording.phase) { _, state in
                if state == .idle && floating.blocked { floating.close() }
            }
            .onDisappear { floating.close() }
    }
    private func phaseButton(_ label: String, value: String) -> some View {
        Button { phase = value } label: {
            Text(label).font(NativeTypography.body(12)).padding(.horizontal, 14).padding(.vertical, 10)
                .background(NativePalette.text(scheme).opacity(phase == value ? 0.06 : 0))
        }.buttonStyle(NativePlainButtonStyle()).accessibilityAddTraits(phase == value ? .isSelected : [])
    }
    private func controls(_ controls: [NativeAppearance.LillControl]) -> some View {
        ForEach(controls) { control in
            if control != controls.first { NativeDivider() }
            percentage(control.label, value: Binding(get: { appearance.lillPercent(control) }, set: { appearance.setLillPercent(control, $0) }))
        }
    }
    private func percentage(_ title: String, value: Binding<Double>) -> some View {
        NativePercentageRow(title: title, value: value).padding(.horizontal, 16)
    }
}

struct NativeShortcutEditor: View {
    @ObservedObject var recording: NativeRecordingModel
    let title: String
    let text: String
    let target: NativeRecordingModel.ShortcutTarget
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            Button { recording.requestShortcutEdit(target) } label: {
                Text(recording.editingShortcut == target ? "Press keys…" : text.split(separator: "+").map { $0 == "fn" ? "Fn" : $0.capitalized }.joined(separator: " + "))
                    .font(NativeTypography.body(12)).lineLimit(1)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 5))
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(NativePalette.line(scheme), lineWidth: 1) }
            }.buttonStyle(NativePlainButtonStyle()).accessibilityLabel("Edit \(title)")
            if recording.pendingShortcut == target {
                Text("After dictation").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                Button { recording.cancelShortcutEdit() } label: { Image(systemName: "xmark") }
                    .buttonStyle(NativePlainButtonStyle()).accessibilityLabel("Cancel pending change")
            } else if recording.editingShortcut == target {
                NativeShortcutRecorder { recording.finishShortcutEdit($0) }.frame(width: 1, height: 1)
                Button { recording.finishShortcutEdit(nil) } label: { Image(systemName: "xmark") }.buttonStyle(NativePlainButtonStyle()).accessibilityLabel("Cancel shortcut edit")
            } else {
                Button {
                    recording.requestShortcutEdit(target, reset: target == .dictation ? "fn" : target == .skip ? "fn+home" : target == .cancel ? "escape" : "option+shift+m")
                } label: { Image(systemName: "arrow.counterclockwise").font(.system(size: 12)) }
                .buttonStyle(NativePlainButtonStyle()).accessibilityLabel("Reset \(title)")
            }
        }.fixedSize()
        .onDisappear {
            if recording.editingShortcut == target || recording.pendingShortcut == target {
                recording.cancelShortcutEdit()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if recording.editingShortcut == target || recording.pendingShortcut == target {
                recording.cancelShortcutEdit()
            }
        }
    }
}
