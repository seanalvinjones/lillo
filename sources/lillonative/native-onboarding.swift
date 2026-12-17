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

struct NativeOnboardingView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: NativeSetupModel
    @ObservedObject var models: NativeModelSettings = .shared
    @ObservedObject private var recording = NativeRecordingModel.shared
    @ObservedObject private var appearance = NativeAppearance.shared
    @State private var selectedModel: NativeEngines.Model = .redux
    @State private var showOtherModels = false
    @State private var checking = false
    @State private var requesting = false
    @State private var practiceText = ""
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                NativeBrand().frame(width: 115, height: 32)
                Spacer()
                Button("Set up later") { model.deferSetup() }.buttonStyle(NativeBorderlessButtonStyle()).disabled(models.preparing != nil)
            }.padding(.bottom, 30)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(stepLabel).font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                    Text(title).font(NativeTypography.heading(36)).padding(.top, 10)
                    Text(subtitle).font(NativeTypography.body(14)).foregroundStyle(.lilloSecondary).lineSpacing(4)
                        .frame(maxWidth: 400, alignment: .leading).padding(.top, 12)
                    Group {
                        if model.step == .permissions { permissionContent }
                        else if model.step == .model { modelContent }
                        else if model.step == .shortcut { shortcutContent }
                    }.padding(.top, 24)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
                    .background(NativeScrollChrome())
            }.scrollIndicators(.hidden)
            if model.step == .permissions {
                Spacer(minLength: 16)
                NativeDivider()
                HStack {
                    Button("Continue") { model.advance() }
                        .buttonStyle(NativeControlButtonStyle(primary: true)).controlSize(.large)
                        .disabled(!model.canAdvance || requesting)
                    Spacer()
                }.frame(height: 64)
                Text("Your voice stays on your Mac.").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
            }
        }
        .font(NativeTypography.body()).padding(36).frame(maxWidth: 650).frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(NativePalette.text(scheme))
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

    private var stepLabel: String {
        switch model.step {
        case .permissions: "1 of 3 · Permissions"
        case .model: "2 of 3 · One-time download"
        case .shortcut, .complete: "3 of 3 · Ready"
        }
    }
    private var title: String {
        switch model.step {
        case .permissions: "Let’s get you talking"
        case .model: "Your voice, on your Mac"
        case .shortcut, .complete: "Speak. It’s written."
        }
    }
    private var subtitle: String {
        switch model.step {
        case .permissions: "Allow Lillo to hear you and place your finished words where you're working."
        case .model: "Download your speech engine once. After that, dictation works locally, even offline."
        case .shortcut, .complete: "Click into any text field, then use your dictation shortcut."
        }
    }
    private var permissionContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            permissionRow("Microphone", detail: "Hear your voice while you're recording.", granted: model.permissions.microphone) {
                requesting = true
                Task {
                    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                        _ = await AVCaptureDevice.requestAccess(for: .audio)
                    } else { openPrivacy("Privacy_Microphone") }
                    model.refreshPermissions(); requesting = false
                }
            }
            NativeDivider()
            permissionRow("Accessibility", detail: "Paste the finished dictation into your chosen field.", granted: model.permissions.accessibility) {
                _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                openPrivacy("Privacy_Accessibility")
            }
            NativeDivider()
            permissionRow("Input Monitoring", detail: "Respond to your dictation shortcut in other apps.", granted: model.permissions.input) {
                _ = CGRequestListenEventAccess()
                openPrivacy("Privacy_ListenEvent")
            }
            Button(checking ? "Checking…" : "Check again", systemImage: "arrow.clockwise") {
                checking = true
                Task {
                    try? await Task.sleep(for: .milliseconds(200))
                    model.refreshPermissions(); checking = false
                }
            }.buttonStyle(NativeBorderlessButtonStyle()).disabled(checking)
            Text(NativeShortcutStartup.isPreview
                 ? "Meeting system-audio permission is optional here and can be enabled in Settings. This preview has its own macOS permission identity."
                 : "Meeting system-audio permission is optional here and can be enabled in Settings.")
                .font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
        }
    }
    private var modelContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "arrow.down.to.line").font(.system(size: 20)).foregroundStyle(.lilloSecondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your local speech engine").font(NativeTypography.body(14, weight: .medium))
                    Text(selectedModel.label).font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                    if models.preparing != nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(preparationText).font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                        }.padding(.top, 6)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if selectedModel == .redux { Text("Recommended").font(NativeTypography.caption).foregroundStyle(.lilloSecondary) }
            }.padding(.horizontal, 16).padding(.vertical, 18)
                .frame(maxWidth: 400, alignment: .leading)
                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(NativePalette.line(scheme), lineWidth: 1) }
            if models.preparing != nil {
                Button("Cancel") { models.cancelPreparation() }.buttonStyle(NativeBorderlessButtonStyle())
            } else {
                Button(models.downloaded.contains(selectedModel) ? "Continue" : "Download & Continue") {
                    Task { await model.prepareModel(selectedModel, using: models) }
                }.buttonStyle(NativeControlButtonStyle(primary: true)).controlSize(.large)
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
            if let error = models.error { Text(error).font(NativeTypography.body(13)).foregroundStyle(.orange).textSelection(.enabled) }
            Text("Your voice stays on your Mac.").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
            Button("Back") { model.back() }.buttonStyle(NativeBorderlessButtonStyle()).disabled(models.preparing != nil)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var preparationText: String {
        if let progress = models.progress, progress.phase == "downloading", let completed = progress.completed, let total = progress.total {
            return "Downloading model files: \(completed) of \(total)"
        }
        return "Preparing your Mac…"
    }
    private var shortcutContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(recording.holdToTalk ? "Hold to speak. Release to paste." : "Press once to speak. Press again to paste.").font(NativeTypography.body(13)).foregroundStyle(.lilloSecondary)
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
                .padding(.horizontal, 20).padding(.vertical, 12).frame(height: 120)
                .overlay(alignment: .topLeading) {
                    if practiceText.isEmpty {
                        Text("Say what’s on your mind.").font(NativeTypography.body(16)).foregroundStyle(.lilloSecondary)
                            .padding(.horizontal, 20).padding(.top, 18).allowsHitTesting(false)
                    }
                }
                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(NativePalette.line(scheme), lineWidth: 1) }
                .frame(maxWidth: 400)
                .accessibilityLabel("Try your first dictation")
            Text(NativeShortcutStartup.isPreview
                 ? "Quit the installed Lillo app before enabling preview shortcuts."
                 : "Your shortcut stays available when the window is closed.")
                .font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
            if let error = recording.error { Text(error).font(NativeTypography.body(13)).foregroundStyle(.orange).textSelection(.enabled) }
        }
    }
    private func permissionRow(_ title: String, detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle" : "circle").foregroundStyle(.lilloSecondary).padding(.top, 3)
            VStack(alignment: .leading, spacing: 5) { Text(title).font(NativeTypography.body(14, weight: .medium)); Text(detail).font(NativeTypography.body(13)).foregroundStyle(.lilloSecondary) }
            Spacer(minLength: 10)
            Button(granted ? "Allowed" : "Allow", action: action).buttonStyle(NativeBorderlessButtonStyle()).disabled(granted || requesting)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func openPrivacy(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
