import CoreGraphics
import CoreAudio
import Foundation
import Testing
@testable import LilloCore
@testable import LilloNative

struct AudioInputTests {
    @Test func inputDiscoveryReadsHardwareMetadataWithoutStartingCapture() throws {
        let devices = try AudioInputs.available()
        #expect(devices.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty && $0.deviceID != 0 })
        #expect(Set(devices.map(\.id)).count == devices.count)
    }

    @Test func disconnectedSelectionFallsBackToDefaultAndRecoversAfterReconnect() throws {
        let inputs = [AudioInput(id: "built-in", name: "Microphone", deviceID: 1),
                      AudioInput(id: "usb", name: "Microphone", deviceID: 2)]
        #expect(try AudioInputs.resolve("", available: inputs) == nil)
        #expect(try AudioInputs.resolve("usb", available: inputs)?.deviceID == 2)
        #expect(try AudioInputs.resolve("unplugged", available: inputs) == nil)
        #expect(try AudioInputs.resolve("usb", available: [inputs[0]]) == nil)
        #expect(try AudioInputs.resolve("usb", available: inputs)?.deviceID == 2)
        #expect(try AudioInputs.resolve("usb", available: [AudioInput(id: "usb", name: "Renamed", deviceID: 9)])?.deviceID == 9)
    }

    @Test func staleDefaultUsesAvailableBuiltInThenAnotherInput() throws {
        let virtual = AudioInput(id: "virtual", name: "BlackHole 2ch", deviceID: 1)
        let builtIn = AudioInput(id: "built-in", name: "MacBook Pro Microphone", deviceID: 2)
        let usb = AudioInput(id: "usb", name: "USB Microphone", deviceID: 3)
        let available = [virtual, builtIn, usb]
        #expect(try AudioInputs.usableInput("missing", available: available, defaultID: 3) == usb)
        #expect(try AudioInputs.usableInput("missing", available: available, defaultID: 99) == builtIn)
        #expect(try AudioInputs.usableInput("usb", available: available, defaultID: 99) == usb)
        #expect(try AudioInputs.usableInput("missing", available: [usb], defaultID: nil) == usb)
        #expect(throws: AudioInputs.Failure.self) { try AudioInputs.usableInput("missing", available: [], defaultID: nil) }
    }

    @MainActor @Test func nativeMicrophoneChoiceSurvivesReopenWithoutTouchingStandardDefaults() throws {
        let suite = "lillo-audio-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = NativeAudioSettings(defaults: defaults, directory: directory)
        #expect(model.inputUID.isEmpty)
        for _ in 0..<20 {
            model.inputUID = "usb"
            #expect(NativeAudioSettings(defaults: defaults, directory: directory).inputUID == "usb")
            model.inputUID = ""
            #expect(NativeAudioSettings(defaults: defaults, directory: directory).inputUID.isEmpty)
        }
    }

    @MainActor @Test func refreshDevicesActuallyRescansInputsAndOutputs() throws {
        let suite = "lillo-audio-refresh-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var inputScans = 0, outputScans = 0
        let model = NativeAudioSettings(defaults: defaults,
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            availableInputs: {
                inputScans += 1
                return [AudioInput(id: "mic-\(inputScans)", name: "Microphone \(inputScans)", deviceID: UInt32(inputScans))]
            }, availableOutputs: {
                outputScans += 1
                return [AudioDeviceInfo(id: "speaker-\(outputScans)", name: "Speaker \(outputScans)", deviceID: UInt32(outputScans))]
            })
        for pass in 1...20 {
            model.refresh()
            #expect(model.inputs.first?.id == "mic-\(pass)")
            #expect(model.outputs.first?.id == "speaker-\(pass)")
            #expect(model.error == nil)
        }
        #expect(inputScans == 20 && outputScans == 20)
    }

    @Test @MainActor func inputChangesRefreshChoicesWithoutLosingPreference() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let builtin = AudioInput(id: "local", name: "Built-in", deviceID: 10)
        let usb = AudioInput(id: "usb", name: "USB Mic", deviceID: 11)
        var connected = [builtin]
        var scans = 0
        let model = NativeAudioSettings(defaults: defaults,
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(suite),
            availableInputs: { scans += 1; return connected }, availableOutputs: { [] })
        model.refresh()
        #expect(model.inputOptions.map { $0.0 } == ["lillo:auto", "", "local"])
        connected.append(usb)
        model.scheduleScan()
        model.scheduleScan()
        let deadline = ContinuousClock.now + .seconds(5)
        while scans < 2, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(400))
        #expect(scans == 2)
        #expect(model.inputOptions.last?.1 == usb.name)
        model.selection = usb.id
        connected = [builtin]
        model.refresh()
        #expect(model.inputOptions.last?.1.contains("Built-in") == true)
        #expect(model.inputUID == usb.id)
        connected.append(usb)
        model.refresh()
        #expect(model.inputOptions.last?.1 == usb.name)
        #expect(defaults.string(forKey: "nativeAudioInputUID") == usb.id)
        model.inputUID = ""
        #expect(defaults.string(forKey: "nativeAudioInputUID") == "")
    }

    @Test @MainActor func prefersNewHardwareOverLoopback() {
        let mac = AudioInput(id: "mac", name: "Built-in", deviceID: 1)
        let usb = AudioInput(id: "usb", name: "Headset", deviceID: 2)
        let loop = AudioInput(id: "loop", name: "Loopback", deviceID: 3)
        let types = ["mac": kAudioDeviceTransportTypeBuiltIn, "usb": kAudioDeviceTransportTypeUSB, "loop": kAudioDeviceTransportTypeVirtual]
        #expect(NativeAudioSettings.preferred([mac, usb, loop], types: types, recent: ["loop","usb"], preferred: "", system: 3) == usb)
        #expect(NativeAudioSettings.preferred([mac, loop], types: types, recent: [], preferred: "", system: 3) == mac)
    }
    @Test func summaryFormatting() {
        let lines = SummaryLine.parse("## Summary\nThe **team** agreed.\n### Next steps\n- [ ] Send the plan")
        #expect(lines.map(\.text) == ["The team agreed.", "Next steps", "Send the plan"])
        #expect(lines[1].heading && lines[2].bullet)
    }

    @Test @MainActor func menuCopyShortcutsAreDistinctAndIgnoreRepeat() throws {
        let shortcuts = NativeShortcuts()
        var copied = [String]()
        shortcuts.onCopy = { kind in copied.append(kind == .meeting ? "meeting" : "dictation") }
        for code: CGKeyCode in [2, 46] {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
            event.flags = [.maskCommand, .maskAlternate, .maskShift]
            #expect(shortcuts.receive(.keyDown, event))
            event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
            #expect(shortcuts.receive(.keyDown, event))
        }
        #expect(copied == ["dictation","meeting"])
    }
}
