import Foundation
import Testing
@testable import LilloCore

struct HandyStreamingWorkerTests {
    private func fixture(extra: String = "") throws -> (URL, HandyStreamingTranscriber) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lillo-stream-worker-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let helper = root.appendingPathComponent("helper")
        let script = """
        #!/usr/bin/env python3
        import sys,json,time
        def reply(event,text='',samples=0):
            print(json.dumps(dict(event=event,text=text,samples=samples)),flush=True)
        reply('ready')
        n=0
        for line in sys.stdin:
            request=json.loads(line)
            op=request['operation']
            \(extra)
            if op=='begin': n=0; reply('begun')
            elif op=='feed': n+=len(request['samples']); reply('partial','partial words',n)
            elif op=='finalize': reply('final','complete words',n)
        """
        try script.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let model = root.appendingPathComponent("model")
        try Data().write(to: model)
        return (root, HandyStreamingTranscriber(executable: helper, model: model, idleTimeout: .seconds(60),
            requestTimeout: .milliseconds(300), loadTimeout: .seconds(5)))
    }
    @Test func reusesLoadedModelAndChecksAllFedSamples() async throws {
        let (root, engine) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try await engine.warmUp()
        let pid = await engine.processID
        for _ in 0..<4 {
            let id = UUID()
            try await engine.begin(id)
            #expect(try await engine.feed([0, 0.1, 0.2], for: id) == "partial words")
            #expect(try await engine.finish(id) == "complete words")
            #expect(await engine.processID == pid)
        }
        await engine.shutdown()
    }
    @Test func incompleteAcknowledgmentFailsClosed() async throws {
        let (root, engine) = try fixture(extra: "if op=='feed': reply('fed','',0); continue")
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(); try await engine.begin(id)
        await #expect(throws: ReduxFailure.self) { _ = try await engine.feed([1], for: id) }
        #expect(await engine.processID == nil)
    }
    @Test func timeoutAndCancelPermitFreshSessionsWithoutStaleCancellation() async throws {
        let (root, engine) = try fixture(extra: "if op=='feed': time.sleep(10)")
        defer { try? FileManager.default.removeItem(at: root) }
        let first = UUID(); try await engine.begin(first)
        await #expect(throws: ReduxFailure.self) { _ = try await engine.feed([1], for: first) }
        let second = UUID(); try await engine.begin(second)
        let pid = await engine.processID
        await engine.cancel(first)
        #expect(await engine.processID == pid)
        let feed = Task { try await engine.feed([1], for: second) }
        try await Task.sleep(for: .milliseconds(30)); feed.cancel()
        _ = try? await feed.value
        let third = UUID(); try await engine.begin(third)
        await engine.cancel(third)
        #expect(await engine.processID == nil)
    }
    @Test func idleTimeoutDoesNotUnloadActiveStream() async throws {
        let (root, engine) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        await engine.setIdleTimeout(.milliseconds(30))
        let id = UUID(); try await engine.begin(id)
        let pid = await engine.processID
        try await Task.sleep(for: .milliseconds(80))
        #expect(await engine.processID == pid)
        _ = try await engine.feed([1, 0], for: id)
        _ = try await engine.finish(id)
        for _ in 0..<100 where await engine.processID != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await engine.processID == nil)
    }
}
