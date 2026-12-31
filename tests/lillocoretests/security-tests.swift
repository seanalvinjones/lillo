import Foundation
import Darwin
import Testing
@testable import LilloCore
@testable import LilloNative

@Suite(.serialized) struct SecurityTests {
    private func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lillo-security-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    private func mode(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    @Test func newFilesArePrivateWhicheverWayTheyAreWritten() async throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let before = umask(0o022); defer { umask(before) }
        PrivateFiles.restrictNewFiles()
        let folder = root.appendingPathComponent("a/b"), file = folder.appendingPathComponent("transcript.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "words".write(to: file, atomically: true, encoding: .utf8)
        let id = UUID(), meetings = root.appendingPathComponent("meetings"), store = NativeMeetings(root: meetings)
        try await store.save(NativeMeeting(id: id, directory: folder, title: "Private"))
        #expect(try mode(file) & 0o077 == 0)
        #expect(try mode(folder) & 0o077 == 0)
        #expect(try mode(meetings.appendingPathComponent(id.uuidString + "/meeting.json")) & 0o077 == 0)
    }

    @Test func helpersNeverInheritRedirectsOrSecrets() {
        let value = PrivateFiles.helperEnvironment(["HOME": "/h", "REGISTRY_URL": "https://bad.test", "MODEL_REGISTRY_URL": "x",
            "DYLD_INSERT_LIBRARIES": "/x.dylib", "HF_TOKEN": "secret"], adding: ["LILLO_ASR_VARIANT": "v3"])
        #expect(value == ["HOME": "/h", "LILLO_ASR_VARIANT": "v3"])
    }

    @Test func savedPathsCannotPointOutsideTheirOwnFolder() async throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), other = UUID(), outside = URL(fileURLWithPath: "/etc/hosts")
        let recordings = root.appendingPathComponent("native-recordings"), history = NativeHistory(root: recordings)
        try await history.save(NativeHistoryRecord(id: id, created: Date(), audio: outside, raw: "", text: "hello", completed: true))
        let record = try #require(try await history.records().first)
        #expect(record.audio.path == recordings.appendingPathComponent(id.uuidString + "/hosts").path)

        let folder = root.appendingPathComponent("native-meetings"), meetings = NativeMeetings(root: folder)
        try await meetings.save(NativeMeeting(id: id, directory: URL(fileURLWithPath: "/Applications"), title: "Moved"))
        #expect(try await meetings.records().first?.directory.path == folder.appendingPathComponent(id.uuidString).path)

        // A file that claims to be a different meeting is not shown as that meeting.
        let wrong = folder.appendingPathComponent(other.uuidString)
        try FileManager.default.createDirectory(at: wrong, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: folder.appendingPathComponent(id.uuidString + "/meeting.json"), to: wrong.appendingPathComponent("meeting.json"))
        #expect(try await meetings.records().count == 1)
    }

    @Test func linkedMetadataIsRefused() throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let preferences = root.appendingPathComponent("native-preferences")
        try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: true)
        let real = root.appendingPathComponent("real.json"); try Data("{}".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: preferences.appendingPathComponent("history-edits.json"), withDestinationURL: real)
        #expect(throws: (any Error).self) { try HistoryEdits.snapshot(directory: root) }
    }

    @Test func deletingAMeetingTakesItsSummaryAndQuestionsWithIt() async throws {
        let root = try scratch(); defer { try? FileManager.default.removeItem(at: root) }
        let trash = root.appendingPathComponent("trash"), key = "native:" + UUID().uuidString
        let edits = LibraryEdits(root: root.appendingPathComponent("edits")), answers = MeetingAnswers(root: root.appendingPathComponent("answers"))
        try await edits.update(meetingID: key, generatedNotes: "Private summary")
        try await answers.append(meetingID: key, question: "Q", answer: MeetingAnswer(text: "A", quotes: []))
        try await edits.remove(meetingID: key, recycleRoot: trash)
        try await answers.remove(meetingID: key, recycleRoot: trash)
        #expect(try await edits.read(meetingID: key).generatedNotes == nil)
        #expect(try await answers.read(meetingID: key).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 2)
        try await edits.remove(meetingID: key, recycleRoot: trash)
    }

    @Test @MainActor func otherProgramsCannotStartRecordingUnlessAllowed() async throws {
        let suite = "lillo-security-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let models = NativeModelSettings(runtime: NativeModelRuntime(initial: .redux, defaults: defaults,
            unavailableReason: { nil }, supportsAdditionalModels: { true }, replace: { _ in }, warm: {}))
        var allowed = false
        let router = NativeControlRouter(models: models, state: { [:] }, skip: {}, cancel: {}, allowsRecording: { allowed })
        func send(_ operation: String) async throws -> [String: Any] {
            let reply = await router.handle(try JSONSerialization.data(withJSONObject: ["operation": operation, "payload": [:]]))
            return try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        }
        for operation in ["dictation.start", "dictation.toggle", "dictation.toggle-polished", "meeting.start", "meeting.toggle"] {
            let reply = try await send(operation)
            #expect(reply["ok"] as? Bool == false)
            #expect(reply["error"] as? String == NativeExternalRecording.refusal)
        }
        // Stopping is never refused; with no recorder attached both reach the next check.
        #expect(try await send("meeting.stop")["error"] as? String != NativeExternalRecording.refusal)
        allowed = true
        #expect(try await send("meeting.start")["error"] as? String != NativeExternalRecording.refusal)
    }

    @Test func localModelRequestsRefuseRedirects() async throws {
        // A stand-in local server answers with a redirect to a second address.
        let (port, server) = try RedirectServer.start()
        defer { server.stop() }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/generate")!)
        request.httpMethod = "POST"; request.httpBody = Data("private words".utf8); request.timeoutInterval = 5
        let (_, response) = try await LocalModelRequests.session.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 307)
        #expect(server.connections == 1)
    }

    @Test func removedMeetingsAreKnownAndOversizedEditsKeepTheOldFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let edits = LibraryEdits(root: root)
        try await edits.update(meetingID: "kept", title: "Kept")
        try await edits.update(meetingID: "gone", removed: true)
        #expect(try await edits.removedIDs() == ["gone"])
        await #expect(throws: (any Error).self) {
            try await edits.update(meetingID: "kept", notes: String(repeating: "x", count: 16_000_001))
        }
        #expect(try await edits.read(meetingID: "kept").title == "Kept")
    }

    @Test func textWithoutSpacesIsCutIntoSafeParts() {
        let long = String(repeating: "\u{4f1a}", count: 30_000)
        let parts = LocalNotes.spans("hello " + long)
        #expect(parts.first == "hello" && parts.allSatisfy { $0.count <= 12_000 })
        #expect(parts.dropFirst().joined() == long)
    }
}

private final class RedirectServer: @unchecked Sendable {
    private let descriptor: Int32, lock = NSLock()
    private var count = 0
    var connections: Int { lock.withLock { count } }
    private init(_ descriptor: Int32) { self.descriptor = descriptor }
    func stop() { Darwin.shutdown(descriptor, SHUT_RDWR); close(descriptor) }
    static func start() throws -> (UInt16, RedirectServer) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in(); address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && listen(fd, 4) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard ready else { close(fd); throw POSIXError(.EADDRINUSE) }
        let port = UInt16(bigEndian: address.sin_port), server = RedirectServer(fd)
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                server.lock.withLock { server.count += 1 }
                var buffer = [UInt8](repeating: 0, count: 4096)
                _ = recv(client, &buffer, buffer.count, 0)
                let reply = "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:\(port)/stolen\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                _ = reply.withCString { Darwin.send(client, $0, strlen($0), 0) }
                close(client)
            }
        }
        return (port, server)
    }
}
