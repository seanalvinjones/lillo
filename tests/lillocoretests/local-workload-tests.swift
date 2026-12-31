import Foundation
import Testing
@testable import LilloCore

private final class WorkloadProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var active = 0
    nonisolated(unsafe) static var maximum = 0
    private var finished = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.active += 1; Self.maximum = max(Self.maximum, Self.active); Self.lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { [self] in
            Self.lock.lock()
            guard !finished else { Self.lock.unlock(); return }
            finished = true; Self.active -= 1; Self.lock.unlock()
            let answer = #"{"text":"Friday","quotes":["Launch Friday."]}"#
            let data = try! JSONSerialization.data(withJSONObject: ["response": answer])
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {
        Self.lock.lock(); defer { Self.lock.unlock() }
        if !finished { finished = true; Self.active -= 1 }
    }
    static func reset() { lock.lock(); active = 0; maximum = 0; lock.unlock() }
    static func peak() -> Int { lock.lock(); defer { lock.unlock() }; return maximum }
    static func count() -> Int { lock.lock(); defer { lock.unlock() }; return active }
}

@Suite(.serialized) struct LocalWorkloadTests {
    @Test func nextPolishWaitsForCancelledRequestTeardownInsteadOfRejectingIt() async throws {
        actor Held {
            var continuation: CheckedContinuation<Void, Never>?
            var calls = 0
            func send() async {
                calls += 1
                if calls == 1 { await withCheckedContinuation { continuation = $0 } }
            }
            func waiting() -> Bool { continuation != nil }
            func release() { continuation?.resume(); continuation = nil }
        }
        let held = Held()
        let requests = LocalModelRequests(transport: { request, _ in
            await held.send()
            return (Data("ok".utf8), URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 2, textEncodingName: nil))
        })
        let request = URLRequest(url: URL(string: "http://127.0.0.1/fixture")!)
        let first = Task { try await requests.send(request, session: .shared, kind: .polishing) }
        while !(await held.waiting()) { await Task.yield() }
        first.cancel()
        let next = Task { try await requests.send(request, session: .shared, kind: .polishing) }
        try await Task.sleep(for: .milliseconds(10))
        await held.release()
        do { _ = try await first.value; Issue.record("Cancelled request succeeded") } catch {}
        let result = try await next.value
        #expect(result.0 == Data("ok".utf8))
        #expect(await held.calls == 2)
    }
    @Test func polishingPreemptsBackgroundAndCancellationReleasesAdmissionTwentyTimes() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkloadProtocol.self]
        let session = URLSession(configuration: config), requests = LocalModelRequests()
        defer { session.invalidateAndCancel() }
        for _ in 0..<20 {
            WorkloadProtocol.reset()
            let notes = Task {
                return try await LocalNotes(session: session, requests: requests).notes(from: "Launch Friday.")
            }
            let deadline = ContinuousClock.now + .seconds(2)
            while WorkloadProtocol.count() == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
            #expect(WorkloadProtocol.count() == 1)
            let result = try await LocalPolisher(session: session, requests: requests).polish("Launch Friday.", budget: .seconds(2))
            #expect(!result.usedFallback)
            do { _ = try await notes.value; Issue.record("Background request was not preempted") }
            catch { #expect(error is LocalModelRequests.Preempted) }
            #expect(WorkloadProtocol.peak() == 1)
            let cancelled = Task { try await LocalNotes(session: session, requests: requests).notes(from: "Launch Friday.") }
            let cancelDeadline = ContinuousClock.now + .seconds(2)
            while WorkloadProtocol.count() == 0, ContinuousClock.now < cancelDeadline { try await Task.sleep(for: .milliseconds(1)) }
            cancelled.cancel()
            do { _ = try await cancelled.value; Issue.record("Cancelled request succeeded") } catch {}
            let recovered = try await LocalQuestions(session: session, requests: requests).answer("When?", transcript: "Launch Friday.")
            #expect(recovered.text == "Friday")
            #expect(WorkloadProtocol.count() == 0)
        }
    }
    @Test func notesAndQuestionsDoNotPileUpLocalRequests() async throws {
        WorkloadProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkloadProtocol.self]
        let session = URLSession(configuration: config)
        let requests = LocalModelRequests()
        defer { session.invalidateAndCancel() }
        async let notes = try? LocalNotes(session: session, requests: requests).notes(from: "Launch Friday.")
        async let question = try? LocalQuestions(session: session, requests: requests).answer("When?", transcript: "Launch Friday.")
        _ = await (notes, question)
        #expect(WorkloadProtocol.peak() == 1)
    }
}
