import CoreAudio
import Foundation

public struct AudioDeviceInfo: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let deviceID: AudioDeviceID
    public init(id: String, name: String, deviceID: AudioDeviceID) {
        self.id = id; self.name = name; self.deviceID = deviceID
    }
}
public typealias AudioInput = AudioDeviceInfo

public enum AudioInputs {
    public enum Failure: LocalizedError {
        case unavailable, system(OSStatus)
        public var errorDescription: String? {
            switch self {
            case .unavailable: "No default microphone is available. Connect a microphone or select an input in System Settings."
            case .system(let code): "Could not configure the microphone (\(code))."
            }
        }
    }

    /// A missing preferred device falls back to the system default. The stored
    /// choice is preserved so it is used again if the device reconnects.
    public static func resolve(_ uid: String, available: [AudioInput]) throws -> AudioInput? {
        guard !uid.isEmpty else { return nil }
        return available.first(where: { $0.id == uid })
    }

    /// macOS can temporarily report a stale default device after a disconnect.
    /// Prefer that default only if it is still an input; otherwise use the
    /// built-in microphone, then another currently available input.
    public static func usableInput(_ uid: String, available: [AudioInput], defaultID: AudioDeviceID?) throws -> AudioInput {
        if let preferred = try resolve(uid, available: available) { return preferred }
        if let fallback = available.first(where: { $0.deviceID == defaultID }) { return fallback }
        if let builtIn = available.first(where: { $0.name.localizedCaseInsensitiveContains("MacBook") && $0.name.localizedCaseInsensitiveContains("Microphone") }) { return builtIn }
        guard let fallback = available.first else { throw Failure.unavailable }
        return fallback
    }

    /// Resolve the physical default input before constructing the engine. Leaving
    /// AUHAL on its implicit input/output aggregate can fail on repeated starts
    /// when the Mac's input and output are separate USB devices.
    public static func defaultInputDevice() throws -> AudioDeviceID {
        var property = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
            &property, 0, nil, &size, &device))
        guard device != kAudioObjectUnknown else { throw Failure.unavailable }
        return device
    }

    public static func available() throws -> [AudioInput] {
        try devices(scope: kAudioDevicePropertyScopeInput)
    }

    static func devices(scope: AudioObjectPropertyScope) throws -> [AudioDeviceInfo] {
        var property = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size))
        guard size > 0 else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        let status = devices.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, $0.baseAddress!)
        }
        try check(status)
        return devices.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size).compactMap { device in
            var input = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &input, 0, nil, &bytes) == noErr, bytes > 0,
                  let uid = string(device, selector: kAudioDevicePropertyDeviceUID),
                  let name = string(device, selector: kAudioObjectPropertyName) else { return nil }
            return AudioInput(id: uid, name: name, deviceID: device)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func check(_ status: OSStatus) throws {
        if status != noErr { throw Failure.system(status) }
    }

    private static func string(_ device: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var property = AudioObjectPropertyAddress(mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(device, &property, 0, nil, &size, $0)
        }
        guard status == noErr else { return nil }
        return value as String
    }
}
