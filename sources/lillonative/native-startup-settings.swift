import SwiftUI
import ServiceManagement
import LilloCore
import LilloOverlay

enum NativeLoginStatus { case disabled, enabled, approvalRequired, unavailable }

@MainActor
struct NativeLoginRuntime {
    var status: () -> NativeLoginStatus
    var enable: () throws -> Void
    var disable: () throws -> Void
    static var live: Self {
        Self(status: {
            switch SMAppService.mainApp.status {
            case .enabled: .enabled
            case .requiresApproval: .approvalRequired
            case .notRegistered: .disabled
            default: .unavailable
            }
        }, enable: { try SMAppService.mainApp.register() },
        disable: { try SMAppService.mainApp.unregister() })
    }
}

@MainActor
final class NativeStartupSettings: ObservableObject {
    static let shared = NativeStartupSettings(
        legacy: try? Data(contentsOf: LibraryStore.productionDirectory.appendingPathComponent("settings_store.json")),
        production: !NativeShortcutStartup.isPreview,
        applyOverlayPosition: { lilloNativeOverlaySetPositionPreference($0) },
        resetCustomPosition: { NativeOverlayPlacement.shared.resetDefault() })
    private let defaults: UserDefaults
    private let login: NativeLoginRuntime
    private let resetCustomPosition: () -> Void
    private let applyOverlayPosition: (LilloOverlayPosition) -> Void
    @Published var overlayPosition: LilloOverlayPosition {
        didSet { defaults.set(overlayPosition.rawValue, forKey: "nativeOverlayPosition"); applyOverlayPosition(overlayPosition); resetCustomPosition() }
    }
    let production: Bool
    @Published var showMenuBarIcon: Bool { didSet { defaults.set(showMenuBarIcon, forKey: "nativeShowMenuBarIcon") } }
    @Published var startHidden: Bool { didSet { defaults.set(startHidden, forKey: "nativeStartHidden") } }
    @Published private(set) var loginStatus: NativeLoginStatus
    @Published private(set) var error: String?
    var loginEnabled: Bool { loginStatus == .enabled }

    init(defaults: UserDefaults = .standard, legacy: Data?, production: Bool,
         login: NativeLoginRuntime = .live, applyOverlayPosition: @escaping (LilloOverlayPosition) -> Void = { _ in },
         resetCustomPosition: @escaping () -> Void = {}) {
        self.defaults = defaults; self.production = production; self.login = login
        self.applyOverlayPosition = applyOverlayPosition
        self.resetCustomPosition = resetCustomPosition
        let object = legacy.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let settings = object?["settings"] as? [String: Any] ?? object
        overlayPosition = LilloOverlayPosition(rawValue: defaults.string(forKey: "nativeOverlayPosition") ?? settings?["overlay_position"] as? String ?? "bottom") ?? .bottom
        showMenuBarIcon = defaults.object(forKey: "nativeShowMenuBarIcon") as? Bool ?? settings?["show_tray_icon"] as? Bool ?? true
        startHidden = defaults.object(forKey: "nativeStartHidden") as? Bool ?? settings?["start_hidden"] as? Bool ?? false
        // Login registration is owned by macOS, never inferred from old JSON.
        // Merely opening settings must not register this app or its preview.
        loginStatus = production ? login.status() : .disabled
        applyOverlayPosition(overlayPosition)
    }
    func suppressWindow(arguments: [String]) -> Bool { startHidden || arguments.contains("--start-hidden") }
    func refreshLogin() {
        let current = production ? login.status() : .disabled
        if loginStatus != current { loginStatus = current }
    }
    func setLoginEnabled(_ enabled: Bool) {
        guard production else { return }
        error = nil
        do { if enabled { try login.enable() } else { try login.disable() } }
        catch { self.error = "Login setting could not be changed: \(error.localizedDescription)" }
        refreshLogin()
    }
}

struct NativeStartupSettingsView: View {
    @ObservedObject private var model = NativeStartupSettings.shared
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        NativeSettingsGroup(title: "App") {
            NativeSettingRow(title: "Start Hidden", description: "Keep the window closed when Lillo starts. Open it from the Dock or menu bar.", descriptionAsHelp: true) {
                Toggle("Start hidden", isOn: $model.startHidden).labelsHidden().toggleStyle(NativeToggleStyle(showsLabel: false)).fixedSize()
            }
            NativeDivider()
            NativeSettingRow(title: "Launch on Startup", description: "Start Lillo when you sign in to your Mac.", descriptionAsHelp: true) {
                Toggle("Launch at login", isOn: Binding(get: { model.loginEnabled }, set: { model.setLoginEnabled($0) }))
                    .labelsHidden().toggleStyle(NativeToggleStyle(showsLabel: false)).fixedSize().disabled(!model.production)
            }
            NativeDivider()
            NativeSettingRow(title: "Show Tray Icon", description: "Show Lillo in the macOS menu bar.", descriptionAsHelp: true) {
                Toggle("Show menu bar icon", isOn: $model.showMenuBarIcon)
                    .labelsHidden().toggleStyle(NativeToggleStyle(showsLabel: false)).fixedSize()
            }
            NativeDivider()
            NativeSettingRow(title: "Overlay Position", description: "Choose where The Lill appears while recording. Hidden leaves dictation active without showing The Lill.", descriptionAsHelp: true) {
                NativeChoice(title: "The Lill Position", selection: $model.overlayPosition, options: LilloOverlayPosition.allCases.map { ($0, $0.title) })
            }
            NativeDivider()
            NativeModelRetentionView()
            if !model.production {
                Text("Available in the installed app. This preview stays out of your login items.")
                    .font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
            } else if model.loginStatus == .approvalRequired {
                Text("Allow Lillo in System Settings → General → Login Items to finish enabling this.")
                    .font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(NativeBorderlessButtonStyle())
            }
            if let error = model.error { Text(error).font(NativeTypography.caption).foregroundStyle(.red) }
        }.onAppear { model.refreshLogin() }
            .onChange(of: scenePhase) { _, phase in if phase == .active { model.refreshLogin() } }
    }
}
