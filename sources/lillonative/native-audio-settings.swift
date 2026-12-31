import CoreAudio
import SwiftUI
import LilloCore

@MainActor
final class NativeAudioSettings: ObservableObject {
    static let shared = NativeAudioSettings()
    private let defaults: UserDefaults
    @Published var inputUID: String { didSet { defaults.set(inputUID, forKey: "nativeAudioInputUID") } }
    @Published private var automatic: Bool
    private var recentInputs: [String] = []
    private var types: [String: UInt32] = [:]
    var selection: String {
        get { automatic ? "lillo:auto" : inputUID }
        set {
            automatic = newValue == "lillo:auto"
            defaults.set(automatic, forKey: "lilloAutoMic")
            if !automatic { inputUID = newValue }
        }
    }
    static func preferred(_ devices: [AudioInput], types: [String: UInt32], recent: [String], preferred: String, system: AudioDeviceID?) -> AudioInput? {
        let hardware = devices.filter { device in
            let type = types[device.id]
            return [kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeBluetooth,
                    kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeThunderbolt].contains(where: { $0 == type })
                || (type == kAudioDeviceTransportTypeBuiltIn && device.name.localizedCaseInsensitiveContains("external"))
        }
        for id in recent + [preferred] {
            if let item = hardware.first(where: { $0.id == id }) { return item }
        }
        return hardware.first(where: { $0.deviceID == system }) ?? hardware.first ??
            devices.first(where: { types[$0.id] == kAudioDeviceTransportTypeBuiltIn })
    }
    var autoDevice: AudioInput? { Self.preferred(inputs, types: types, recent: recentInputs, preferred: inputUID, system: defaultInputID) }
    var recordingUID: String { automatic ? (autoDevice?.id ?? "") : inputUID }
    private func transport(_ id: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0, size: UInt32 = 4
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return 0 }
        return value
    }
    @Published var inputs: [AudioInput] = []
    @Published var outputs: [AudioDeviceInfo] = []
    @Published var sound: SoundPreferences {
        didSet {
            defaults.set(sound.feedback, forKey: "nativeAudioFeedback")
            defaults.set(sound.muteDuringRecording, forKey: "nativeMuteWhileRecording")
            defaults.set(SoundPreferences.clamp(sound.volume), forKey: "nativeFeedbackVolume")
            defaults.set(sound.output, forKey: "nativeFeedbackOutput")
            defaults.set(sound.theme, forKey: "nativeFeedbackTheme")
        }
    }
    @Published var error: String?
    private let availableInputs: () throws -> [AudioInput]
    private let availableOutputs: () throws -> [AudioDeviceInfo]

    init(defaults: UserDefaults = .standard, directory: URL = LibraryStore.productionDirectory,
         availableInputs: @escaping () throws -> [AudioInput] = { try AudioInputs.available() },
         availableOutputs: @escaping () throws -> [AudioDeviceInfo] = { try AudioOutputs.available() }) {
        self.defaults = defaults
        automatic = defaults.object(forKey: "lilloAutoMic") as? Bool ?? true
        self.availableInputs = availableInputs
        self.availableOutputs = availableOutputs
        let legacy = try? Data(contentsOf: directory.appendingPathComponent("settings_store.json"))
        var imported = SoundPreferences(legacy: legacy)
        if let value = defaults.object(forKey: "nativeAudioFeedback") as? Bool { imported.feedback = value }
        if let value = defaults.object(forKey: "nativeMuteWhileRecording") as? Bool { imported.muteDuringRecording = value }
        if let value = defaults.object(forKey: "nativeFeedbackVolume") as? Double { imported.volume = SoundPreferences.clamp(value) }
        imported.output = defaults.string(forKey: "nativeFeedbackOutput") ?? imported.output
        imported.theme = defaults.string(forKey: "nativeFeedbackTheme") ?? imported.theme
        sound = imported
        var input = defaults.string(forKey: "nativeAudioInputUID")
        if input == nil, let legacy,
           let object = try? JSONSerialization.jsonObject(with: legacy) as? [String: Any] {
            let settings = object["settings"] as? [String: Any] ?? object
            if let name = settings["selected_microphone"] as? String, name != "Default", !name.isEmpty {
                input = (try? availableInputs())?.first(where: { $0.name == name || $0.id == name })?.id ?? "unavailable:\(name)"
            }
        }
        inputUID = input ?? ""
    }

    @Published private(set) var defaultInputID: AudioDeviceID?
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var pendingScan: Task<Void, Never>?
    var observingInputs: Bool { listeners.count == 2 }

    var inputOptions: [(String, String)] {
        let system = inputs.first { $0.deviceID == defaultInputID }
        let systemLabel = system.map { "System Default · " + $0.name } ?? "System Default"
        let autoLabel = "Automatic · " + (autoDevice?.name ?? system?.name ?? "System Default")
        var choices = [("lillo:auto", autoLabel), ("", systemLabel)] + inputs.map { ($0.id, $0.name) }
        if !automatic && !inputUID.isEmpty && !inputs.contains(where: { $0.id == inputUID }) {
            let fallback = try? AudioInputs.usableInput(inputUID, available: inputs, defaultID: defaultInputID)
            choices.append((inputUID, fallback.map { "Disconnected · Using " + $0.name } ?? "Microphone disconnected"))
        }
        return choices
    }

    func startMonitoring() {
        guard listeners.isEmpty else { return }
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                      mElement: kAudioObjectPropertyElementMain)
            let callback: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor in self?.scheduleScan() }
            }
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, callback) == noErr {
                listeners.append((address, callback))
            }
        }
        refresh()
    }

    func scheduleScan() {
        pendingScan?.cancel()
        pendingScan = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            self?.refresh()
        }
    }

    func stopMonitoring() {
        pendingScan?.cancel()
        for (var address, callback) in listeners {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, callback)
        }
        listeners.removeAll()
    }

    func refresh() {
        defaultInputID = try? AudioInputs.defaultInputDevice()
        do {
            let found = try availableInputs()
            let old = Set(inputs.map(\.id))
            let current = Set(found.map(\.id))
            recentInputs.removeAll { !current.contains($0) }
            if !old.isEmpty { recentInputs.insert(contentsOf: found.map(\.id).filter { !old.contains($0) }, at: 0) }
            types = Dictionary(found.map { ($0.id, transport($0.deviceID)) }, uniquingKeysWith: { first, _ in first })
            inputs = found
            outputs = try availableOutputs()
            error = nil
            if inputUID.hasPrefix("unavailable:"), let input = inputs.first(where: { $0.name == String(inputUID.dropFirst(12)) }) {
                inputUID = input.id
            }
            if let output = outputs.first(where: { $0.name == sound.output }) { sound.output = output.id }
        }
        catch { self.error = error.localizedDescription }
    }
}

struct NativeAudioSettingsView: View {
    @ObservedObject private var settings = NativeAudioSettings.shared
    @State private var refreshing = false
    private var outputOptions: [(String, String)] {
        var choices = [("", "Default")] + settings.outputs.map { ($0.id, $0.name) }
        if !choices.contains(where: { $0.0 == settings.sound.output }) { choices.append((settings.sound.output, "Selected output unavailable")) }
        return choices
    }
    var body: some View {
        NativeSettingsGroup(title: "Sound") {
            NativeSettingRow(title: "Microphone", description: "Automatic prefers a connected headset or USB mic for the next recording.") {
                NativeChoice(title: "Microphone", selection: $settings.selection, options: settings.inputOptions)
            }
            NativeDivider()
            NativeSettingRow(title: "Mute while recording") {
                Toggle("Mute while recording", isOn: $settings.sound.muteDuringRecording).labelsHidden().toggleStyle(NativeToggleStyle(showsLabel: false)).fixedSize()
            }
            NativeDivider()
            NativeSettingRow(title: "Audio feedback") {
                Toggle("Audio feedback", isOn: $settings.sound.feedback).labelsHidden().toggleStyle(NativeToggleStyle(showsLabel: false)).fixedSize()
            }
            if settings.sound.feedback {
                NativeDivider()
                NativeSettingRow(title: "Sound") {
                    NativeChoice(title: "Sound", selection: $settings.sound.theme, options: [("marimba", "Marimba"), ("pop", "Pop"), ("custom", "Custom")])
                }
            }
            NativeDivider()
            NativeSettingRow(title: "Output device") {
                NativeChoice(title: "Output device", selection: $settings.sound.output, options: outputOptions).disabled(!settings.sound.feedback)
            }
            NativeDivider()
            NativePercentageRow(title: "Volume", value: $settings.sound.volume).padding(.horizontal, NativeCardLayout.horizontal).disabled(!settings.sound.feedback)
        }.onAppear { settings.refresh() }
        HStack {
            Button {
                guard !refreshing else { return }
                refreshing = true
                Task {
                    settings.refresh()
                    try? await Task.sleep(for: .milliseconds(350))
                    refreshing = false
                }
            } label: {
                HStack(spacing: 7) {
                    if refreshing { ProgressView().controlSize(.mini) }
                    else { Image(systemName: "arrow.clockwise") }
                    Text(refreshing ? "Refreshing…" : "Refresh Devices")
                }
            }.buttonStyle(NativeBorderlessButtonStyle()).disabled(refreshing).opacity(refreshing ? 0.52 : 1)
                .animation(.easeOut(duration: 0.16), value: refreshing)
            Spacer()
        }.padding(.top, -18)
        if let error = settings.error { Text(error).font(NativeTypography.detail).foregroundStyle(.red) }
    }
}
