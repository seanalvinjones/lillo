import Foundation
import AVFoundation
import Testing
import LilloCore
@testable import LilloNative

@MainActor
struct VocabularyCaptureTests {
    @Test func recordedPronunciationIsPreservedForTheSavedCorrection() async throws {
        let root = URL(fileURLWithPath: "/synthetic-vocabulary-sample")
        let audio = root.appendingPathComponent("audio.caf")
        let saved = root.appendingPathComponent("saved-sample")
        var preserved: (URL, URL, String)?
        var claimed: (URL, String, String)?
        let runtime = NativeVocabularyCaptureRuntime(root: root, permission: {}, unavailable: { nil },
            start: { _ in }, stop: { audio }, recognize: { _ in "charge bee" }, retain: { _ in }, release: { _ in },
            removeTemporary: { _ in }, preserve: { folder, source, spoken in
                preserved = (folder, source, spoken); return saved
            }, claim: { claimed = ($0, $1, $2) })
        let model = NativeVocabularyCapture(runtime: runtime)
        await model.start(); model.stop(); await model.wait()
        #expect(preserved?.1 == audio && preserved?.2 == "charge bee")
        #expect(model.sampleURL == saved)
        let words = try NativeVocabularyRule.adding(spoken: model.result ?? "", written: "Chargebee", to: [])
        #expect(DictionaryCorrection.apply("send it to charge bee today", words: words, threshold: 0.18) == "send it to Chargebee today")
        try model.claim(spoken: model.result ?? "", written: "Chargebee")
        #expect(claimed?.0 == saved && claimed?.1 == "charge bee" && claimed?.2 == "Chargebee")
        #expect(model.sampleURL == nil)
    }

    @Test func unclaimedPronunciationIsDiscardedAcrossTwentyRetries() async {
        let root = URL(fileURLWithPath: "/synthetic-vocabulary-discard")
        var generation = 0
        var discarded: [URL] = []
        let runtime = NativeVocabularyCaptureRuntime(root: root, permission: {}, unavailable: { nil },
            start: { _ in }, stop: { root.appendingPathComponent("audio.caf") }, recognize: { _ in "sample" },
            retain: { _ in }, release: { _ in }, removeTemporary: { _ in },
            preserve: { _, _, _ in generation += 1; return root.appendingPathComponent("saved-\(generation)") },
            discard: { discarded.append($0) })
        let model = NativeVocabularyCapture(runtime: runtime)
        for pass in 1...20 {
            await model.start(); model.stop(); await model.wait()
            #expect(model.sampleURL == root.appendingPathComponent("saved-\(pass)"))
        }
        #expect(discarded == (1..<20).map { root.appendingPathComponent("saved-\($0)") })
        model.cancel()
        #expect(discarded.count == 20 && model.sampleURL == nil && model.result == nil)
    }

    @Test func recordedPronunciationIsConvertedBeforeRecognition() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = root.appendingPathComponent("audio.caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000))
        buffer.frameLength = 8_000
        for frame in 0..<8_000 { buffer.floatChannelData![0][frame] = 0.1 }
        let archive = try AudioArchive(url: audio, format: format)
        archive.append(buffer)
        _ = try archive.finish()
        var recognizedInput: URL?
        let runtime = NativeVocabularyCaptureRuntime(root: root, permission: {}, unavailable: { nil },
            start: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }, stop: { audio }, prepare: { source, destination in
                _ = try ReduxAudio.prepare(recording: source, destination: destination)
                return destination
            }, recognize: { input in
                recognizedInput = input
                return "Lillo"
            }, retain: { _ in }, release: { _ in }, removeTemporary: { _ in })
        let model = NativeVocabularyCapture(runtime: runtime)
        await model.start()
        model.stop()
        await model.wait()
        let input = try #require(recognizedInput)
        #expect(input.pathExtension == "f32")
        #expect((try Data(contentsOf: input)).count == 8_000 * MemoryLayout<Float>.size)
        #expect(model.result == "Lillo" && model.error == nil)
    }

    @Test func twentyCaptureAndCancelCyclesReleaseOwnershipAndOnlyReturnSpokenWords() async {
        var starts = 0, stops = 0, retains = 0, releases = 0, cleanups = 0
        let root = URL(fileURLWithPath: "/synthetic-vocabulary")
        let runtime = NativeVocabularyCaptureRuntime(root: root, permission: {}, unavailable: { nil },
            start: { _ in starts += 1 }, stop: { stops += 1; return root.appendingPathComponent("audio.caf") },
            recognize: { _ in "  Lillo!?  " }, retain: { _ in retains += 1 }, release: { _ in releases += 1 },
            removeTemporary: { _ in cleanups += 1 })
        let model = NativeVocabularyCapture(runtime: runtime)
        for _ in 0..<20 {
            await model.start()
            #expect(model.phase == .listening)
            model.stop(); await model.wait()
            #expect(model.phase == .idle && model.result == "Lillo" && model.error == nil)
            await model.start()
            model.cancel()
            #expect(model.phase == .idle && model.result == nil)
        }
        #expect(starts == 40 && stops == 40 && retains == 40 && releases == 40 && cleanups == 40)
    }
    @Test func cancelledRecognitionCannotFillOrOverlapTheNextCapture() async throws {
        var pending: CheckedContinuation<String, Error>?
        var starts = 0, releases = 0
        let runtime = NativeVocabularyCaptureRuntime(root: URL(fileURLWithPath: "/synthetic"), permission: {}, unavailable: { nil }, start: { _ in starts += 1 }, stop: { URL(fileURLWithPath: "/synthetic/audio") },
            recognize: { _ in try await withCheckedThrowingContinuation { pending = $0 } }, retain: { _ in }, release: { _ in releases += 1 }, removeTemporary: { _ in })
        let model = NativeVocabularyCapture(runtime: runtime)
        for _ in 0..<20 {
            await model.start(); model.stop()
            for _ in 0..<100 where pending == nil { await Task.yield() }
            let completion = try #require(pending); pending = nil
            let count = starts
            model.cancel()
            #expect(model.phase == .cancelling)
            await model.start()
            #expect(starts == count)
            completion.resume(returning: "Stale result")
            await model.wait()
            #expect(model.result == nil && model.phase == .idle)
        }
        #expect(starts == 20 && releases == 20)
    }
    @Test func cancellationDuringPermissionNeverStartsMicrophone() async throws {
        var permission: CheckedContinuation<Void, Never>?
        var starts = 0
        let model = NativeVocabularyCapture(runtime: NativeVocabularyCaptureRuntime(root: URL(fileURLWithPath: "/synthetic"), permission: { await withCheckedContinuation { permission = $0 } }, unavailable: { nil }, start: { _ in starts += 1 }, stop: { URL(fileURLWithPath: "/synthetic/audio") }, recognize: { _ in "unused" }, retain: { _ in }, release: { _ in }, removeTemporary: { _ in }))
        let start = Task { await model.start() }
        for _ in 0..<100 where permission == nil { await Task.yield() }
        let continuation = try #require(permission)
        model.cancel(); continuation.resume(); await start.value
        #expect(starts == 0 && model.phase == .idle)
    }
    @Test func failureAndConflictsRemainRetryable() async {
        var blocked = true, failStart = true, empty = true, releases = 0
        let model = NativeVocabularyCapture(runtime: NativeVocabularyCaptureRuntime(root: URL(fileURLWithPath: "/synthetic"), permission: {}, unavailable: { blocked ? "Busy" : nil }, start: { _ in if failStart { throw CocoaError(.fileReadUnknown) } }, stop: { URL(fileURLWithPath: "/synthetic/audio") }, recognize: { _ in empty ? "  " : "word." }, retain: { _ in }, release: { _ in releases += 1 }, removeTemporary: { _ in }))
        await model.start(); #expect(model.error == "Busy" && model.phase == .idle)
        blocked = false
        await model.start(); #expect(model.error != nil && model.phase == .idle && releases == 1)
        failStart = false
        await model.start(); model.stop(); await model.wait()
        #expect(model.error != nil && model.result == nil && model.phase == .idle)
        empty = false
        await model.start(); model.stop(); await model.wait()
        #expect(model.error == nil && model.result == "word" && releases == 3)
    }
}
