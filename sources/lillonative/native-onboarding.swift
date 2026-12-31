import SwiftUI
import AVFoundation
@preconcurrency import ApplicationServices
import LilloCore

struct NativePermissionSnapshot: Equatable {
    let microphone: Bool
    let accessibility: Bool
    let input: Bool
    let systemAudio: Bool
    var dictationReady: Bool { microphone && accessibility && input }
    static func current() -> Self {
        Self(microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
             accessibility: AXIsProcessTrusted(), input: CGPreflightListenEventAccess(),
             systemAudio: CGPreflightScreenCaptureAccess())
    }
}

@MainActor
final class NativeSetupModel: ObservableObject {
    enum Step: Int { case permissions, model, shortcut, complete }
    static let shared = NativeSetupModel()
    @Published private(set) var step: Step
    @Published private(set) var permissions: NativePermissionSnapshot
    @Published var modelPrepared = false
    let returningUser: Bool
    private let defaults: UserDefaults
    private let check: @MainActor () -> NativePermissionSnapshot

    init(defaults: UserDefaults = .standard, returningUser: Bool? = nil,
         check: @escaping @MainActor () -> NativePermissionSnapshot = { .current() }) {
        self.defaults = defaults; self.check = check
        let returning = returningUser ?? Self.hasSavedModelSelection()
        self.returningUser = returning
        let permissions = check()
        self.permissions = permissions
        if defaults.bool(forKey: "nativeSetupComplete") { step = .complete }
        else if !permissions.dictationReady { step = .permissions }
        else { step = returning ? .shortcut : .model }
    }
    var canAdvance: Bool {
        switch step {
        case .permissions: permissions.dictationReady
        case .model: modelPrepared
        case .shortcut: true
        case .complete: false
        }
    }
    func refreshPermissions() {
        permissions = check()
        if step != .complete, !permissions.dictationReady { step = .permissions }
    }
    func advance() {
        guard canAdvance else { return }
        switch step {
        case .permissions: step = returningUser ? .shortcut : .model
        case .model: step = .shortcut
        case .shortcut: defaults.set(true, forKey: "nativeSetupComplete"); step = .complete
        case .complete: break
        }
    }
    func back() {
        if step == .shortcut { step = .model }
        else if step == .model { step = .permissions }
    }
    func deferSetup() { step = .complete }
    func reopen() {
        permissions = check()
        step = permissions.dictationReady ? (returningUser ? .shortcut : .model) : .permissions
    }
    func prepareModel(_ choice: NativeEngines.Model, using models: NativeModelSettings) async {
        guard step == .model, models.preparing == nil else { return }
        modelPrepared = false
        await models.select(choice)
        guard step == .model else { return }
        modelPrepared = models.error == nil && models.preparing == nil && models.selected == choice && models.engineAvailable
        if modelPrepared { advance() }
    }
    static func hasSavedModelSelection(directory: URL = LibraryStore.productionDirectory) -> Bool {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("settings_store.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let settings = object["settings"] as? [String: Any] ?? object
        let identifier = (settings["selected_model"] as? String ?? "").lowercased()
        let model: NativeEngines.Model
        if identifier == "sense-voice-int8" { model = .sensevoice }
        else if identifier.contains("parakeet"), identifier.contains("redux") { model = .redux }
        else if identifier.contains("parakeet"), identifier.contains("v3") { model = .v3 }
        else if identifier.contains("parakeet"), identifier.contains("v2") { model = .v2 }
        else { return false }
        // Legacy ONNX preferences alone do not prove a usable native download.
        return NativeModelCache.isPresent(at: directory.appendingPathComponent("models/" + model.directory), model: model)
    }
}

/// The dotted waves from Lillo's emails, at their natural 12:7 shape along the
/// bottom of setup, low enough to stay clear of the text.
struct NativeOnboardingWaves: View {
    private static let art = NativeVisualAssets.image("lillo-waves.webp")
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { space in
            if let art = Self.art {
                let width = max(space.size.width, 680)
                Image(nsImage: art).renderingMode(.template).resizable().interpolation(.high)
                    .foregroundStyle(NativePalette.text(scheme))
                    .frame(width: width, height: width * 7 / 12)
                    .mask { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.3)], startPoint: .top, endPoint: .bottom) }
                    .opacity(scheme == .dark ? 0.34 : 0.28)
                    .position(x: space.size.width / 2, y: space.size.height - width * 7 / 24 + width * 0.35)
            }
        }.clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct NativeOnboardingView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: NativeSetupModel
    @ObservedObject var models: NativeModelSettings = .shared
    var applicationURL = Bundle.main.bundleURL
    @ObservedObject private var recording = NativeRecordingModel.shared
    @ObservedObject private var appearance = NativeAppearance.shared
    @State private var selectedModel: NativeEngines.Model = .redux
    @State private var showOtherModels = false
    @State private var checking = false
    @State private var requesting = false
    @State private var practiceText = ""
    @Environment(\.scenePhase) private var scenePhase

    @ViewBuilder var body: some View {
        if !FileManager.default.isExecutableFile(atPath: NativeEngines.helper.path) {
            VStack(spacing: 20) {
                NativeBrand().frame(width: 94, height: 27)
                Text("Explore Lillo").font(NativeTypography.heading(29))
                Text("This source preview includes the interface and a separate local library. Live dictation and audio transcription require speech workers and models that aren’t part of a plain build. Run build-app.sh to include them.")
                    .multilineTextAlignment(.center).frame(maxWidth: 390)
                Button("Explore Preview") { model.deferSetup() }
                    .buttonStyle(NativeControlButtonStyle(primary: true))
            }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            setup
        }
    }

    private var setup: some View {
        VStack(spacing: 0) {
            HStack {
                NativeBrand().frame(width: 94, height: 27)
                Spacer()
                Button("Set up later") { model.deferSetup() }
                    .buttonStyle(NativeControlButtonStyle())
                    .overlay { RoundedRectangle(cornerRadius: 100, style: .circular).strokeBorder(scheme == .dark ? Color.white : NativePalette.text(scheme), lineWidth: 1).allowsHitTesting(false) }.disabled(models.preparing != nil)
            }.padding(.horizontal, 30).padding(.top, 40).padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 0) {
                    Text(stepLabel).font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                    Text(title).font(NativeTypography.heading(29)).padding(.top, 8)
                    Text(subtitle).font(NativeTypography.body()).foregroundStyle(.lilloSecondary)
                        .lineSpacing(3).lineLimit(2, reservesSpace: true).frame(maxWidth: 400).padding(.top, 9)
                    Group {
                        if model.step == .permissions { permissionContent }
                        else if model.step == .model { modelContent }
                        else if model.step == .shortcut { shortcutContent }
                    }.padding(.top, 20)
                }
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 530)
                .padding(.horizontal, 24).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .top)
                .background(NativeScrollChrome())
            }
            .scrollIndicators(.hidden)
            .id(model.step)
            footer
                .frame(height: 42)
                .padding(.horizontal, 30).padding(.top, 8).padding(.bottom, 22)
        }
        .font(NativeTypography.body())
        .foregroundStyle(NativePalette.text(scheme))
        .background { NativeOnboardingWaves() }
        .background(NativePalette.background(scheme))
        .tint(NativePalette.accent(scheme))
        .toggleStyle(NativeToggleStyle())
        .buttonStyle(NativeControlButtonStyle())
        .preferredColorScheme(appearance.colorScheme)
        .onAppear { selectedModel = models.selected; model.refreshPermissions() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { model.refreshPermissions() } }
        .onChange(of: selectedModel) { _, _ in model.modelPrepared = false }
        .onDisappear { recording.finishShortcutEdit(nil) }
        .onChange(of: model.step) { _, _ in recording.finishShortcutEdit(nil) }
    }

    private var footer: some View {
        HStack {
            if model.step == .permissions {
                Button(checking ? "Checking…" : "Check again", systemImage: "arrow.clockwise") {
                    checking = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(200))
                        model.refreshPermissions(); checking = false
                    }
                }.buttonStyle(NativeControlButtonStyle()).disabled(checking)
            } else {
                Button("Back") { model.back() }
                    .buttonStyle(NativeControlButtonStyle())
                    .overlay { RoundedRectangle(cornerRadius: 100, style: .circular).strokeBorder(scheme == .dark ? Color.white : NativePalette.text(scheme), lineWidth: 1).allowsHitTesting(false) }
                    .disabled(models.preparing != nil || recording.editingShortcut != nil)
            }
            Spacer()
            switch model.step {
            case .permissions:
                Button("Continue") { model.advance() }
                    .disabled(!model.canAdvance || requesting)
                    .background(NativePalette.background(scheme), in: RoundedRectangle(cornerRadius: 100, style: .circular))
            case .model:
                if models.preparing != nil {
                    Button("Cancel") { models.cancelPreparation() }
                } else {
                    Button(models.downloaded.contains(selectedModel) ? "Continue" : "Download & Continue") {
                        Task { await model.prepareModel(selectedModel, using: models) }
                    }
                }
            case .shortcut:
                Button("Finish") { model.advance() }
                    .disabled(recording.editingShortcut != nil || recording.phase != .idle || recording.isStarting)
            case .complete:
                EmptyView()
            }
        }
        .buttonStyle(NativeControlButtonStyle(primary: true))
        .controlSize(.large)
    }

    private var stepLabel: String {
        switch model.step {
        case .permissions: "1 of 3 · Permissions"
        case .model: "2 of 3 · One-time download"
        case .shortcut, .complete: "3 of 3 · Ready"
        }
    }
    private var title: String {
        switch model.step {
        case .permissions: "Let’s Get You Talking"
        case .model: "Your Voice, on Your Mac"
        case .shortcut, .complete: "Speak. It’s Written."
        }
    }
    private var subtitle: String {
        switch model.step {
        case .permissions: "Give Lillo access to your microphone, keyboard shortcut and the app you’re writing in."
        case .model: "Download your speech engine once. After that, dictation works locally, even offline."
        case .shortcut, .complete: "Click into any text field, then use your dictation shortcut."
        }
    }
    private var permissionContent: some View {
        VStack(spacing: 11) {
            VStack(spacing: 0) {
                permissionRow("Microphone", detail: "Record your voice.", granted: model.permissions.microphone) {
                    requesting = true
                    Task {
                        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                            _ = await AVCaptureDevice.requestAccess(for: .audio)
                        } else { openPrivacy("Privacy_Microphone") }
                        model.refreshPermissions(); requesting = false
                    }
                }
                NativeDivider()
                permissionRow("Accessibility", detail: "Paste text where you’re typing.", granted: model.permissions.accessibility) {
                    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                    openPrivacy("Privacy_Accessibility")
                }
                NativeDivider()
                permissionRow("Input Monitoring", detail: "Listen for your dictation shortcut.", granted: model.permissions.input) {
                    _ = CGRequestListenEventAccess()
                    openPrivacy("Privacy_ListenEvent")
                }
            }.modifier(NativeTableSurface())
            if applicationURL.pathExtension == "app", !model.permissions.accessibility || !model.permissions.input {
                HStack(spacing: 9) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: applicationURL.path))
                        .resizable().frame(width: 34, height: 34)
                        .accessibilityLabel("Drag Lillo to System Settings")
                        .onDrag { NSItemProvider(object: applicationURL as NSURL) }
                    Text("If Lillo isn’t listed, drag this icon into Accessibility or Input Monitoring.")
                        .font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: 380)
            }
        }
    }
    private var modelContent: some View {
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: "arrow.down.to.line").font(.system(size: 20)).foregroundStyle(.lilloSecondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your local speech engine").font(NativeTypography.body())
                    Text(selectedModel.label).font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                    if models.preparing != nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(preparationText).font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                        }.padding(.top, 6)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if selectedModel == .redux { Text("Recommended").font(NativeTypography.caption).foregroundStyle(.lilloSecondary) }
            }.padding(.horizontal, NativeCardLayout.horizontal).padding(.vertical, 18)
                .multilineTextAlignment(.leading).modifier(NativeTableSurface()).frame(maxWidth: 420)
            if models.preparing == nil {
                Button("Other Models") { showOtherModels.toggle() }.buttonStyle(NativeBorderlessButtonStyle())
                    .accessibilityValue(showOtherModels ? "Expanded" : "Collapsed")
                if showOtherModels {
                    VStack(spacing: 12) {
                        ForEach(NativeEngines.Model.approved) { choice in
                            NativeModelCard(model: choice, active: choice == models.selected && models.engineAvailable && models.downloaded.contains(choice),
                                downloaded: models.downloaded.contains(choice), preparing: false, disabled: false,
                                canRemove: false, showRemoval: false, preparationLabel: "", select: {
                                    selectedModel = choice
                                    Task { await model.prepareModel(choice, using: models) }
                                }, remove: {}, cancel: {})
                        }
                    }
                }
            }
            if let error = models.error { NativeNotice(error).textSelection(.enabled) }
        }.frame(maxWidth: .infinity)
    }
    private var preparationText: String {
        if let progress = models.progress, progress.phase == "downloading", let completed = progress.completed, let total = progress.total {
            return "Downloading model files: \(completed) of \(total)"
        }
        return "Preparing your Mac…"
    }
    private var shortcutContent: some View {
        VStack(spacing: 11) {
            HStack(spacing: 12) {
                Button { recording.beginShortcutEdit(.dictation) } label: {
                    Text(recording.editingShortcut == .dictation ? "Press keys…" : recording.shortcutLabel.split(separator: "+").map { $0 == "fn" ? "Fn" : $0.capitalized }.joined(separator: " + "))
                        .font(NativeTypography.body(16)).padding(11)
                        .frame(minWidth: 60, minHeight: 60)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(NativePlainButtonStyle()).accessibilityLabel("Edit dictation shortcut")
                    .disabled(recording.phase != .idle || recording.isStarting)
                if recording.editingShortcut == .dictation {
                    NativeShortcutRecorder { recording.finishShortcutEdit($0) }.frame(width: 1, height: 1)
                    Button("Cancel") { recording.finishShortcutEdit(nil) }.buttonStyle(NativeBorderlessButtonStyle())
                }
            }
            if !recording.shortcutsEnabled && recording.editingShortcut == nil {
                Button("Enable shortcut") { recording.toggleShortcuts() }
            }
            Text(recording.holdToTalk ? "Click below, hold your shortcut and say a few words. Release to paste them here." : "Click below, press your shortcut and speak. Press it again to paste here.")
                .font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
            NativeCanvasEditor(text: $practiceText, fontSize: 16, isDictationPractice: true)
                .padding(.horizontal, 20).padding(.vertical, 12).frame(height: 76)
                .overlay {
                    if practiceText.isEmpty {
                        Text("Say what’s on your mind.").font(NativeTypography.body(16)).foregroundStyle(.lilloSecondary)
                            .padding(.horizontal, 20).allowsHitTesting(false)
                    }
                }
                .background(NativePalette.background(scheme), in: RoundedRectangle(cornerRadius: 16))
                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(NativePalette.line(scheme), lineWidth: 1) }
                .frame(maxWidth: 400)
                .accessibilityLabel("Try your first dictation")
            if let error = recording.error { NativeNotice(error).textSelection(.enabled) }
        }
    }
    private func permissionRow(_ title: String, detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: granted ? "checkmark.circle" : "circle").foregroundStyle(.lilloSecondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 4) { Text(title).font(NativeTypography.body()); Text(detail).font(NativeTypography.detail).foregroundStyle(.lilloSecondary) }
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(granted ? "Allowed" : "Allow", action: action).buttonStyle(NativeBorderlessButtonStyle()).disabled(granted || requesting).frame(width: 72)
        }.multilineTextAlignment(.leading).padding(NativeCardLayout.insets)
    }
    private func openPrivacy(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
