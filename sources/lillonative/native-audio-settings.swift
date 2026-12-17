import SwiftUI
import LilloCore

@MainActor
final class NativeAudioSettings: ObservableObject {
    static let shared = NativeAudioSettings()
    private let defaults: UserDefaults
    @Published var inputUID: String { didSet { defaults.set(inputUID, forKey: "nativeAudioInputUID") } }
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

    func refresh() {
        do {
            inputs = try availableInputs(); outputs = try availableOutputs(); error = nil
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
    private var inputOptions: [(String, String)] {
        var choices = [("", "Default")] + settings.inputs.map { ($0.id, $0.name) }
        if !choices.contains(where: { $0.0 == settings.inputUID }) { choices.append((settings.inputUID, "Selected microphone unavailable · using available input")) }
        return choices
    }
    private var outputOptions: [(String, String)] {
        var choices = [("", "Default")] + settings.outputs.map { ($0.id, $0.name) }
        if !choices.contains(where: { $0.0 == settings.sound.output }) { choices.append((settings.sound.output, "Selected output unavailable")) }
        return choices
    }
    var body: some View {
        NativeSettingsGroup(title: "Sound") {
            NativeSettingRow(title: "Microphone", description: "Choose the microphone used for dictation and meetings.") {
                NativeChoice(title: "Microphone", selection: $settings.inputUID, options: inputOptions)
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
            NativePercentageRow(title: "Volume", value: $settings.sound.volume).padding(.horizontal, 16).disabled(!settings.sound.feedback)
        }.onAppear { settings.refresh() }
        HStack { Spacer()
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
        }
        if let error = settings.error { Text(error).font(NativeTypography.body(13)).foregroundStyle(.red) }
    }
}
