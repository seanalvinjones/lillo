import Foundation
import Testing
@testable import LilloCore

struct RecognitionShutdownTests {
    @Test func stoppedQueueRejectsWarmupTranscriptionAndReplacement() async throws {
        let missing = URL(fileURLWithPath: "/nonexistent-lillo-fixture")
        let backend = ReduxTranscriber(executable: missing, models: missing)
        let queue = RecognitionQueue(backend: backend)
        await queue.shutdown()
        for _ in 0..<20 {
            do { try await queue.warmUp(); Issue.record("Stopped queue warmed") }
            catch { guard case ReduxFailure.stopped = error else { Issue.record("Wrong rejection: \(error)"); return } }
            do { _ = try await queue.transcribe(floatAudio: missing); Issue.record("Stopped queue transcribed") }
            catch { guard case ReduxFailure.stopped = error else { Issue.record("Wrong rejection: \(error)"); return } }
            do { try await queue.replaceBackend(backend); Issue.record("Stopped queue replaced engine") }
            catch { guard case ReduxFailure.stopped = error else { Issue.record("Wrong rejection: \(error)"); return } }
        }
    }
}
