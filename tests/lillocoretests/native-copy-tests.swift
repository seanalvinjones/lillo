import Foundation
import Testing
@testable import LilloNative

@MainActor
struct NativeCopyTests {
    @Test func twentyCopiesUseRecoveredTextAndReportWriterFailures() async throws {
        var copied: [String] = []
        let commands = NativeCopyCommands(read: { $0 == .dictation ? "Saved dictation" : "Saved meeting" },
            write: { copied.append($0); return true })
        for _ in 0..<20 {
            #expect(try await commands.copy(.dictation) == 15)
            #expect(try await commands.copy(.meeting) == 13)
        }
        #expect(copied.count == 40)
        let blank = NativeCopyCommands(read: { _ in " \n\t" }, write: { copied.append($0); return true })
        do { try await blank.copy(.dictation); Issue.record("Blank transcript accepted") } catch {}
        #expect(copied.count == 40)
        let rejected = NativeCopyCommands(read: { _ in "Saved" }, write: { _ in false })
        do { try await rejected.copy(.meeting); Issue.record("Failed writer reported success") } catch {}
    }

    @Test func cancelledRecoveryCannotWriteLater() async throws {
        var continuation: CheckedContinuation<String, Never>?
        var writes = 0
        let commands = NativeCopyCommands(read: { _ in
            await withCheckedContinuation { continuation = $0 }
        }, write: { _ in writes += 1; return true })
        let pending = Task { try await commands.copy(.dictation) }
        while continuation == nil { await Task.yield() }
        commands.cancelPending()
        continuation?.resume(returning: "Late transcript")
        do { _ = try await pending.value; Issue.record("Cancelled recovery succeeded") } catch {}
        #expect(writes == 0)

        continuation = nil
        let taskCancelled = Task { try await commands.copy(.meeting) }
        while continuation == nil { await Task.yield() }
        taskCancelled.cancel()
        continuation?.resume(returning: "Late transcript")
        do { _ = try await taskCancelled.value; Issue.record("Cancelled task succeeded") } catch {}
        #expect(writes == 0)
    }

    @Test func stoppingRouterRejectsPendingAndFutureCopies() async throws {
        let suite = "lillo-copy-stop-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var continuation: CheckedContinuation<String, Never>?
        var writes = 0
        let copying = NativeCopyCommands(read: { _ in
            await withCheckedContinuation { continuation = $0 }
        }, write: { _ in writes += 1; return true })
        let models = NativeModelSettings(runtime: NativeModelRuntime(initial: .redux, defaults: defaults,
            unavailableReason: { nil }, supportsAdditionalModels: { true }, replace: { _ in }, warm: {}))
        let router = NativeControlRouter(models: models, state: { [:] }, skip: {}, cancel: {}, copying: copying)
        let request = Data(#"{"operation":"dictation.copy-last","payload":{}}"#.utf8)
        let pending = Task { await router.handle(request) }
        while continuation == nil { await Task.yield() }
        router.stop()
        continuation?.resume(returning: "Late transcript")
        let response = await pending.value
        #expect((try JSONSerialization.jsonObject(with: response) as? [String: Any])?["ok"] as? Bool == false)
        let next = await router.handle(request)
        #expect((try JSONSerialization.jsonObject(with: next) as? [String: Any])?["ok"] as? Bool == false)
        #expect(writes == 0)
    }
}
