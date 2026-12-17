import CoreAudio
import Foundation

public enum AudioOutputs {
    public static func available() throws -> [AudioDeviceInfo] {
        try AudioInputs.devices(scope: kAudioDevicePropertyScopeOutput)
    }
    public static func defaultDevice() throws -> AudioDeviceID {
        var property = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, &device))
        guard device != kAudioObjectUnknown else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioHardwareBadDeviceError)) }
        return device
    }
    public static func muted(_ device: AudioDeviceID) throws -> Bool {
        var property = muteProperty, value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        try check(AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value))
        return value != 0
    }
    public static func setMuted(_ value: Bool, device: AudioDeviceID) throws {
        var property = muteProperty, settable = DarwinBoolean(false), raw: UInt32 = value ? 1 : 0
        try check(AudioObjectIsPropertySettable(device, &property, &settable))
        guard settable.boolValue else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioHardwareUnsupportedOperationError)) }
        try check(AudioObjectSetPropertyData(device, &property, 0, nil, UInt32(MemoryLayout<UInt32>.size), &raw))
    }
    private static var muteProperty: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }
    private static func check(_ status: OSStatus) throws {
        if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}

public struct SoundPreferences: Equatable, Sendable {
    public var feedback = false
    public var muteDuringRecording = false
    public var volume = 100.0
    public var theme = "marimba"
    public var output = ""
    public init(legacy: Data? = nil) {
        guard let legacy, let object = try? JSONSerialization.jsonObject(with: legacy) as? [String: Any] else { return }
        let settings = object["settings"] as? [String: Any] ?? object
        feedback = settings["audio_feedback"] as? Bool ?? false
        muteDuringRecording = settings["mute_while_recording"] as? Bool ?? false
        volume = Self.clamp((settings["audio_feedback_volume"] as? Double ?? 1) * 100)
        theme = settings["sound_theme"] as? String ?? "marimba"
        output = settings["selected_output_device"] as? String ?? ""
        if output == "Default" { output = "" }
    }
    public static func clamp(_ volume: Double) -> Double {
        volume.isFinite ? min(100, max(0, volume)) : 100
    }
}
