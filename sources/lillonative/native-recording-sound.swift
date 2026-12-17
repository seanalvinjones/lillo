import AppKit
import LilloCore

@MainActor
struct NativeSoundRuntime {
    var defaultOutput: () throws -> UInt32
    var muted: (UInt32) throws -> Bool
    var setMuted: (UInt32, Bool) throws -> Void
    var cue: (Bool, SoundPreferences) -> TimeInterval
    var report: (String) -> Void
}

@MainActor
final class NativeRecordingSound {
    static let shared = NativeRecordingSound(runtime: NativeSoundPlayer.runtime())
    private let runtime: NativeSoundRuntime
    private var preferences: SoundPreferences?
    private var mutedDevice: UInt32?
    private var pendingMute: Task<Void, Never>?
    init(runtime: NativeSoundRuntime) { self.runtime = runtime }

    func begin(_ preferences: SoundPreferences) {
        end(playStop: false)
        self.preferences = preferences
        let cueDuration = preferences.feedback ? runtime.cue(true, preferences) : 0
        guard preferences.muteDuringRecording else { return }
        if cueDuration > 0 {
            pendingMute = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(min(2, cueDuration))) } catch { return }
                guard !Task.isCancelled else { return }
                self?.mute()
            }
        } else { mute() }
    }
    private func mute() {
        guard preferences != nil, mutedDevice == nil else { return }
        do {
            let device = try runtime.defaultOutput()
            if try !runtime.muted(device) {
                try runtime.setMuted(device, true)
                mutedDevice = device
            }
        } catch { runtime.report("Could not mute the output: \(error.localizedDescription)") }
    }
    func end(playStop: Bool = true) {
        pendingMute?.cancel(); pendingMute = nil
        if let device = mutedDevice {
            do {
                if try runtime.muted(device) { try runtime.setMuted(device, false) }
                mutedDevice = nil
            } catch { runtime.report("Could not restore the output: \(error.localizedDescription)") }
        }
        let previous = preferences; preferences = nil
        if playStop, let previous, previous.feedback { _ = runtime.cue(false, previous) }
    }
}

@MainActor
private enum NativeSoundPlayer {
    static var sound: NSSound?
    static func runtime() -> NativeSoundRuntime {
        NativeSoundRuntime(defaultOutput: { try AudioOutputs.defaultDevice() },
            muted: { try AudioOutputs.muted($0) }, setMuted: { try AudioOutputs.setMuted($1, device: $0) },
            cue: play, report: { NativeAudioSettings.shared.error = $0 })
    }
    static func play(start: Bool, preferences: SoundPreferences) -> TimeInterval {
        let suffix = start ? "start" : "stop"
        let theme = ["marimba", "pop", "custom"].contains(preferences.theme.lowercased()) ? preferences.theme.lowercased() : "marimba"
        let name = "\(theme)_\(suffix).wav"
        let root = theme == "custom" ? LibraryStore.productionDirectory : Bundle.main.resourceURL
        guard let root, let cue = NSSound(contentsOf: root.appendingPathComponent(name), byReference: true) else {
            NativeAudioSettings.shared.error = "The selected feedback sound is unavailable."
            return 0
        }
        if !preferences.output.isEmpty {
            let outputs = (try? AudioOutputs.available()) ?? []
            guard let output = outputs.first(where: { $0.id == preferences.output || $0.name == preferences.output }) else {
                NativeAudioSettings.shared.error = "The selected sound output is unavailable."
                return 0
            }
            cue.playbackDeviceIdentifier = output.id
        }
        cue.volume = Float(SoundPreferences.clamp(preferences.volume) / 100)
        sound?.stop(); sound = cue
        return cue.play() ? cue.duration : 0
    }
}
