import Foundation
import Testing
@testable import LilloCore
@testable import LilloNative

@MainActor
private final class SoundHarness {
    var device: UInt32 = 1
    var states: [UInt32: Bool] = [1: false, 2: false]
    var changes: [(UInt32, Bool)] = []
    var cues: [Bool] = []
    var errors: [String] = []
    var duration = 0.0
    func session() -> NativeRecordingSound {
        NativeRecordingSound(runtime: NativeSoundRuntime(defaultOutput: { self.device },
            muted: { self.states[$0] ?? false }, setMuted: { id, state in
                self.states[id] = state; self.changes.append((id, state))
            }, cue: { start, _ in self.cues.append(start); return self.duration }, report: { self.errors.append($0) }))
    }
}

@MainActor
struct RecordingSoundTests {
    @Test func legacyPreferencesImportReadOnlyAndNativeOverridesSurviveTwentyReopens() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "lillo-sound-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("settings_store.json")
        let data = Data(#"{"settings":{"selected_microphone":"Headset","audio_feedback":true,"audio_feedback_volume":0.42,"mute_while_recording":true}}"#.utf8)
        try data.write(to: source)
        let devices = { [AudioInput(id: "headset-uid", name: "Headset", deviceID: 1)] }
        let settings = NativeAudioSettings(defaults: defaults, directory: root, availableInputs: devices)
        #expect(settings.inputUID == "headset-uid" && settings.sound.feedback && settings.sound.volume == 42)
        settings.inputUID = ""; settings.sound.feedback = false; settings.sound.volume = 17
        for _ in 0..<20 {
            let reopened = NativeAudioSettings(defaults: defaults, directory: root, availableInputs: devices)
            #expect(reopened.inputUID.isEmpty && !reopened.sound.feedback && reopened.sound.volume == 17)
        }
        #expect(try Data(contentsOf: source) == data)
    }
    @Test func restoresOnlyOwnedMuteOnOriginalDeviceAcrossTwentyCaptures() {
        let harness = SoundHarness(), session = harness.session()
        var preferences = SoundPreferences(); preferences.muteDuringRecording = true
        for _ in 0..<20 {
            harness.device = 1; session.begin(preferences)
            #expect(harness.states[1] == true)
            harness.device = 2; session.end(); session.end()
            #expect(harness.states[1] == false && harness.states[2] == false)
        }
        #expect(harness.changes.count == 40)
        harness.states[1] = true; harness.device = 1
        session.begin(preferences); session.end()
        #expect(harness.states[1] == true && harness.changes.count == 40)
    }
    @Test func cancelledStartSoundCannotMuteAfterRecordingHasEnded() async throws {
        let harness = SoundHarness(); harness.duration = 0.05
        let session = harness.session()
        var preferences = SoundPreferences(); preferences.feedback = true; preferences.muteDuringRecording = true
        session.begin(preferences); session.end()
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.changes.isEmpty && harness.cues == [true, false])
    }
    @Test func manualUnmuteIsNotOverwrittenAndDisabledFeedbackStaysSilent() {
        let harness = SoundHarness(), session = harness.session()
        var preferences = SoundPreferences(); preferences.muteDuringRecording = true
        session.begin(preferences); harness.states[1] = false; session.end()
        #expect(harness.changes.count == 1 && harness.cues.isEmpty)
        session.begin(SoundPreferences()); session.end()
        #expect(harness.changes.count == 1 && harness.cues.isEmpty)
    }
    @Test func importsLegacySoundSettingsWithoutChangingSourceAndClampsVolume() {
        let data = Data(#"{"settings":{"audio_feedback":true,"mute_while_recording":true,"audio_feedback_volume":0.42,"sound_theme":"pop","selected_output_device":"Headset"}}"#.utf8)
        let result = SoundPreferences(legacy: data)
        #expect(result.feedback && result.muteDuringRecording && result.volume == 42)
        #expect(result.output == "Headset" && result.theme == "pop")
        #expect(SoundPreferences.clamp(-5) == 0 && SoundPreferences.clamp(500) == 100)
        #expect(SoundPreferences.clamp(.nan) == 100)
    }
}
