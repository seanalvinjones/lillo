import Foundation
import Darwin
import AVFoundation
import Testing
@testable import LilloCore

@Suite(.serialized) struct ReduxProcessTests {
    private final class LanguageValue: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = "en"
        var value: String {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); defer { lock.unlock() }; stored = newValue }
        }
    }
    @Test func twentyLanguageChangesReachOneWarmHelper() async throws {
        let root = try fixture("""
        printf '{"ready":true}\n'
        while IFS= read -r line; do
          case "$line" in
            *'"operation":"close"'*) exit 0 ;;
            *'"language":"en"'*) printf '{"text":"en-%s"}\n' "$$" ;;
            *'"language":"ja"'*) printf '{"text":"ja-%s"}\n' "$$" ;;
            *) printf '{"error":"language missing"}\n' ;;
          esac
        done
        """)
        defer { try? FileManager.default.removeItem(at: root) }
        let language = LanguageValue()
        let engine = ReduxTranscriber(executable: root.appendingPathComponent("helper"), models: root,
            variant: "sensevoice", languageProvider: { language.value })
        try await engine.warmUp()
        var processes = Set<String>()
        for i in 0..<20 {
            let code = i.isMultiple(of: 2) ? "en" : "ja"
            language.value = code
            let result = try await engine.transcribe(floatAudio: root.appendingPathComponent("fixture.f32"))
            #expect(result.hasPrefix(code + "-"))
            processes.insert(String(result.split(separator: "-").last ?? ""))
        }
        #expect(processes.count == 1)
        await engine.shutdown()
    }

    private actor ProgressLog {
        var updates: [ModelPreparationProgress] = []
        func append(_ value: ModelPreparationProgress) { updates.append(value) }
    }

    @Test func progressDoesNotConsumeReadyAndTwentyRequestsStillWork() async throws {
        let root = try fixture("""
        printf '{"progress":{"phase":"checking"}}\\n'
        printf '{"progress":{"phase":"downloading","completed":2,"total":4}}\\n'
        printf '{"progress":{"phase":"preparing"}}\\n'
        printf '{"ready":true}\\n'
        while IFS= read -r request; do printf '{"text":"kept working"}\\n'; done
        """)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = ReduxTranscriber(executable: root.appendingPathComponent("helper"), models: root)
        let log = ProgressLog()
        try await engine.warmUp(timeout: .seconds(5)) { await log.append($0) }
        let updates = await log.updates
        #expect(updates.map(\.phase) == ["checking", "downloading", "preparing"])
        #expect(updates[1].completed == 2 && updates[1].total == 4)
        for _ in 0..<20 { #expect(try await engine.transcribe(floatAudio: root) == "kept working") }
        await engine.shutdown()
    }

    @Test func repeatedProgressCannotResetTheLoadDeadline() async throws {
        let root = try fixture("""
        while true; do printf '{"progress":{"phase":"checking"}}\\n'; sleep 0.02; done
        """)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = ReduxTranscriber(executable: root.appendingPathComponent("helper"), models: root)
        let start = ContinuousClock.now
        do {
            try await engine.warmUp(timeout: .milliseconds(150))
            Issue.record("Progress-only helper became ready")
        } catch ReduxFailure.timedOut {} catch { Issue.record("Unexpected error: \(error)") }
        #expect(start.duration(to: .now) < .seconds(2))
        await engine.shutdown()
    }

    @Test func invalidProgressFailsClosed() async throws {
        let root = try fixture("""
        printf '{"progress":{"phase":"downloading","completed":9,"total":2}}\\n'
        printf '{"ready":true}\\n'
        """)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = ReduxTranscriber(executable: root.appendingPathComponent("helper"), models: root)
        await #expect(throws: ReduxFailure.self) { try await engine.warmUp() }
        await engine.shutdown()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_DIARIZATION"] == "1"))
    func realDiarizerSeparatesTwoSyntheticVoicesWithoutRecording() async throws {
        let environment = ProcessInfo.processInfo.environment
        let helper = try #require(environment["LILLO_NATIVE_DIARIZER_HELPER"])
        let models = try #require(environment["LILLO_NATIVE_DIARIZER_MODELS"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let audio = root.appendingPathComponent("synthetic-two-voices.caf")
        var output: AVAudioFile? = try AVAudioFile(forWriting: audio, settings: format.settings)
        var ranges: [(Double, Double)] = []
        var frames: AVAudioFramePosition = 0
        let words = [
            "Our design review is scheduled for Friday morning. We should review the new navigation and make sure everyone can find the meeting notes easily.",
            "I agree with the schedule. Please send the updated drawings before Thursday afternoon so the team has enough time to prepare useful feedback.",
            "The first version is ready for review. We have improved the contrast and reduced unnecessary controls. The original recordings will remain safely stored.",
            "Thank you for the update. I will review the changes and collect questions from the team. We can discuss the remaining details at our next meeting."
        ]
        for i in words.indices {
            let clip = root.appendingPathComponent("voice-\(i).caf")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = ["-v", i.isMultiple(of: 2) ? "Samantha" : "Daniel", "-r", "145", "-o", clip.path,
                                 "--data-format=LEF32@16000", "--channels=1", words[i]]
            try process.run(); process.waitUntilExit()
            try #require(process.terminationStatus == 0)
            let input = try AVAudioFile(forReading: clip)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(input.length)))
            try input.read(into: buffer)
            ranges.append((Double(frames) / 16000, Double(frames + input.length) / 16000))
            try output?.write(from: buffer)
            frames += input.length
            let pause = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000))
            pause.frameLength = 16000
            pause.floatChannelData![0].initialize(repeating: 0, count: 16000)
            try output?.write(from: pause)
            frames += 16000
        }
        output = nil
        let engine = ReduxTranscriber(executable: URL(fileURLWithPath: helper), models: URL(fileURLWithPath: models), variant: "diarizer", idleTimeout: .seconds(1))
        defer { Task { await engine.shutdown() } }
        for _ in 0..<2 {
            let turns = try await engine.diarize(audio: audio, timeout: .seconds(600))
            #expect(!turns.isEmpty)
            var dominant: [String] = []
            for range in ranges {
                var coverage: [String: Double] = [:]
                for turn in turns {
                    coverage[turn.speaker, default: 0] += max(0, min(range.1, turn.end) - max(range.0, turn.start))
                }
                let best = try #require(coverage.max(by: { $0.value < $1.value }))
                #expect(best.value > (range.1 - range.0) * 0.5)
                dominant.append(best.key)
            }
            #expect(dominant[0] == dominant[2] && dominant[1] == dominant[3])
            #expect(dominant[0] != dominant[1])
            print("Synthetic diarization: \(turns.count) turns, dominant labels \(dominant), audio \(Double(frames) / 16000)s")
        }
        await engine.shutdown()
    }

    @Test func invalidDiarizationCannotEscapeAsSpeakerEvidence() async throws {
        let root = try fixture("""
        printf '{"ready":true}\\n'
        while IFS= read -r request; do printf '{"turns":[{"speaker":"S1","start":3,"end":2,"quality":0.8}]}\\n'; done
        """)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = ReduxTranscriber(executable: root.appendingPathComponent("helper"), models: root, variant: "diarizer")
        for _ in 0..<20 {
            await #expect(throws: ReduxFailure.self) { try await engine.diarize(audio: root, timeout: .seconds(10)) }
        }
        await engine.shutdown()
    }
    @Test func diarizationReturnsAnonymousTimedEvidenceAcrossTwentyRequests() async throws {
        let root = try fixture("""
        test "$LILLO_ASR_VARIANT" = diarizer || exit 1
        printf '{"ready":true}\\n'
        while IFS= read -r request; do
          case "$request" in
            *diarize*) printf '{"turns":[{"speaker":"S1","start":0.5,"end":2.0,"quality":0.9},{"speaker":"S2","start":1.5,"end":3.0,"quality":0.8}]}\\n' ;;
            *) printf '{"error":"incorrect protocol"}\\n' ;;
          esac
        done
        """)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = ReduxTranscriber(executable: root.appendingPathComponent("helper"), models: root, variant: "diarizer")
        defer { Task { await engine.shutdown() } }
        for _ in 0..<20 {
            let turns = try await engine.diarize(audio: root.appendingPathComponent("synthetic.caf"), timeout: .seconds(10))
            #expect(turns.map(\.speaker) == ["S1", "S2"])
            #expect(turns.first?.start == 0.5 && turns.last?.end == 3)
            #expect(turns.first?.end == 2, "Overlapping evidence must not be flattened into a single guessed speaker")
        }
    }
    // Process launch is setup, not the shutdown/timeout behavior under test.
    // Allow scheduler contention from parallel integration tests; the deliberate
    // unresponsive-request deadline below stays at 50 ms.
    @Test func idleUnloadExitsHelperAndNextRequestLoadsAgain() async throws {
        let root = try fixture("""
        echo $$ > "$LILLO_REDUX_MODEL_DIR/helper.pid"
        printf '{"ready":true}\\n'
        while IFS= read -r request; do printf '{"text":"awake"}\\n'; done
        """)
        defer { try? FileManager.default.removeItem(at: root) }
        let transcriber = ReduxTranscriber(executable: root.appendingPathComponent("helper"), models: root, idleTimeout: .milliseconds(50))
        defer { Task { await transcriber.shutdown() } }
        try await transcriber.warmUp(timeout: .seconds(10))
        let first = try #require(Int32(try String(contentsOf: root.appendingPathComponent("helper.pid"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        for _ in 0..<100 {
            if kill(first, 0) != 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(kill(first, 0) != 0)
        #expect(try await transcriber.transcribe(floatAudio: root, timeout: .seconds(2)) == "awake")
        let next = try #require(Int32(try String(contentsOf: root.appendingPathComponent("helper.pid"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(next != first)
        await transcriber.shutdown()
    }
    @Test func twentyShutdownRestartsDoNotKillReplacementHelpers() async throws {
        let root = try fixture("""
        trap '' TERM
        echo $$ > "$LILLO_REDUX_MODEL_DIR/helper.pid"
        printf '{"ready":true}\\n'
        while IFS= read -r request; do printf '{"text":"replacement alive"}\\n'; done
        while :; do :; done
        """)
        defer { try? FileManager.default.removeItem(at: root) }
        let transcriber = ReduxTranscriber(executable: root.appendingPathComponent("helper"), models: root)
        defer { Task { await transcriber.shutdown() } }
        func helperPID() throws -> Int32 {
            try #require(Int32(try String(contentsOf: root.appendingPathComponent("helper.pid"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        try await transcriber.warmUp(timeout: .seconds(10))
        for _ in 0..<20 {
            let old = try helperPID()
            await transcriber.shutdown()
            try await transcriber.warmUp(timeout: .seconds(10))
            let replacement = try helperPID()
            #expect(replacement != old)
            for _ in 0..<100 {
                if kill(old, 0) != 0 { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(kill(old, 0) != 0)
            #expect(kill(replacement, 0) == 0)
            #expect(try await transcriber.transcribe(floatAudio: root, timeout: .seconds(2)) == "replacement alive")
        }
        let last = try helperPID()
        await transcriber.shutdown()
        for _ in 0..<100 {
            if kill(last, 0) != 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(kill(last, 0) != 0)
    }
    @Test func shutdownReapsOwnedHelperEvenWhenItIgnoresTermination() async throws {
        let root = try fixture("""
        trap '' TERM
        echo $$ > "$LILLO_REDUX_MODEL_DIR/helper.pid"
        printf '{"ready":true}\\n'
        while IFS= read -r request; do :; done
        while :; do :; done
        """)
        defer { try? FileManager.default.removeItem(at: root) }
        let transcriber = ReduxTranscriber(executable: root.appendingPathComponent("helper"), models: root)
        try await transcriber.warmUp(timeout: .seconds(10))
        let pid = try #require(Int32(try String(contentsOf: root.appendingPathComponent("helper.pid"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { if kill(pid, 0) == 0 { kill(pid, SIGKILL) } }
        #expect(kill(pid, 0) == 0)
        await transcriber.shutdown()
        for _ in 0..<100 {
            if kill(pid, 0) != 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(kill(pid, 0) != 0, "An owned helper must not survive shutdown indefinitely")
    }
    @Test func activeSessionKeepsImmediateUnloadFromRestartingEveryPreview() async throws {
        let root = try fixture("""
        echo $$ > "$LILLO_REDUX_MODEL_DIR/helper.pid"
        printf '{"ready":true}\\n'
        count=0
        while IFS= read -r request; do count=$((count + 1)); printf '{"text":"word %s"}\\n' "$count"; done
        """)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = ReduxTranscriber(executable: root.appendingPathComponent("helper"), models: root, idleTimeout: .zero)
        let queue = RecognitionQueue(backend: engine)
        let session = UUID()
        await queue.retainModel(for: session)
        try await queue.warmUp(timeout: .seconds(10))
        for count in 1...20 {
            #expect(try await queue.transcribe(floatAudio: root) == "word \(count)")
        }
        let pid = try #require(Int32(try String(contentsOf: root.appendingPathComponent("helper.pid"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        await queue.releaseModel(for: session)
        for _ in 0..<100 {
            if kill(pid, 0) != 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(kill(pid, 0) != 0)
        await queue.shutdown()
    }

    private func fixture(_ body: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("helper")
        try ("#!/bin/sh\n" + body).write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return root
    }

    @Test func reusesOneHelperForTwentyRequests() async throws {
        let root = try fixture("""
        printf '{"ready":true}\\n'
        count=0
        while IFS= read -r request; do
          count=$((count + 1))
          case "$request" in
            *audio_path*transcribe*|*transcribe*audio_path*) printf '{"text":"result %s"}\\n' "$count" ;;
            *) printf '{"error":"incorrect protocol"}\\n' ;;
          esac
        done
        """)
        defer { try? FileManager.default.removeItem(at: root) }
        let transcriber = ReduxTranscriber(executable: root.appendingPathComponent("helper"), models: root)
        try await transcriber.warmUp(timeout: .seconds(10))
        for count in 1...20 {
            let text = try await transcriber.transcribe(floatAudio: root.appendingPathComponent("audio.f32"), timeout: .seconds(2))
            #expect(text == "result \(count)")
        }
        await transcriber.shutdown()
    }

    @Test func timedOutHelperCanRestartAndDoesNotRemainBusy() async throws {
        let root = try fixture("""
        printf '{"ready":true}\\n'
        while IFS= read -r request; do :; done
        """)
        defer { try? FileManager.default.removeItem(at: root) }
        let transcriber = ReduxTranscriber(executable: root.appendingPathComponent("helper"), models: root)
        for _ in 0..<3 {
            do {
                _ = try await transcriber.transcribe(floatAudio: root, timeout: .milliseconds(50))
                Issue.record("Unresponsive helper returned a result")
            } catch ReduxFailure.timedOut {} catch { Issue.record("Unexpected error: \(error)") }
        }
        await transcriber.shutdown()
    }
}
