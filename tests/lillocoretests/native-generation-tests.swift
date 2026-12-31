import Foundation
import Testing
import AppKit
import SwiftUI
@testable import LilloCore
@testable import LilloNative

private actor GenerationGate {
    var waiting: CheckedContinuation<String, Never>?
    func wait() async -> String { await withCheckedContinuation { waiting = $0 } }
    func isWaiting() -> Bool { waiting != nil }
    func release() { waiting?.resume(returning: "Late notes"); waiting = nil }
}

@MainActor struct NativeGenerationTests {
    @Test(arguments: [false, true]) func shutdownWaitsForGenerationWorkerBeforeReturning(throughRouter: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), meetingID = "native:" + id.uuidString
        var meeting = NativeMeeting(id: id, directory: root.appendingPathComponent(id.uuidString), title: "Fixture")
        meeting.segments = [NativeMeetingSegment(source: "microphone", start: 0, end: 1, text: "Launch Friday.")]
        try await NativeMeetings(root: root.appendingPathComponent("native-meetings")).save(meeting)
        let gate = GenerationGate()
        let generation = NativeGeneration(directory: root, notes: { _, _ in await gate.wait() })
        let suite = "lillo-generation-shutdown-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let models = NativeModelSettings(runtime: NativeModelRuntime(initial: .redux, defaults: defaults,
            unavailableReason: { nil }, supportsAdditionalModels: { true }, replace: { _ in }, warm: {}))
        let router = NativeControlRouter(models: models, state: { [:] }, skip: {}, cancel: {}, generation: generation)
        let request = try JSONSerialization.data(withJSONObject: ["operation": "notes.generate", "payload": ["meeting_id": meetingID]])
        _ = await generation.handle(request)
        for _ in 0..<500 {
            if await gate.isWaiting() { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await gate.isWaiting())
        var returned = false, secondReturned = false
        let shutdown = Task {
            if throughRouter { await router.shutdown() } else { await generation.stop() }
            returned = true
        }
        let second = Task {
            if throughRouter { await router.shutdown() } else { await generation.stop() }
            secondReturned = true
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!returned, "Shutdown must await the owned worker, not just request cancellation")
        #expect(!secondReturned)
        let rejected = throughRouter ? await router.handle(request) : await generation.handle(request)
        #expect((try JSONSerialization.jsonObject(with: rejected) as? [String: Any])?["ok"] as? Bool == false)
        await gate.release()
        await shutdown.value; await second.value
        #expect(returned && secondReturned)
        #expect(try await LibraryEdits(root: root.appendingPathComponent("native-library-edits")).read(meetingID: meetingID).generatedNotes == nil)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"] != nil))
    func nativeDraftDetailRendersWithoutShowingWindow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        var record = NativeMeeting(id: id, directory: root.appendingPathComponent(id.uuidString), title: "Launch planning")
        record.notes = "Keep the release small and easy to test."
        record.status = .complete
        record.segments = [NativeMeetingSegment(source: "microphone", start: 0, end: 1, text: "Maya will test the Friday release.")]
        let model = NativeMeetingModel(directory: root)
        try await NativeMeetings(root: root.appendingPathComponent("native-meetings")).save(record)
        try await LibraryEdits(root: root.appendingPathComponent("native-library-edits")).update(meetingID: "native:" + id.uuidString, generatedNotes: "Summary\nMaya will test the Friday release.\n\nAction items\n• Maya: test the release on Friday.")
        let host = NSHostingView(rootView: ScrollView {
            NativeMeetingDetail(record: record, meetings: model).padding(28)
        }.scrollIndicators(.hidden).frame(width: 720, height: 1050, alignment: .topLeading)
            .background(Color(red: 0.97, green: 0.96, blue: 0.94)).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 1050), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 720, height: 1050)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try data.write(to: output.appendingPathComponent("native-meeting-draft-light.png"))
        #expect(!window.isVisible && !window.isKeyWindow)
        #expect(data.count > 1000)
        window.contentView = nil
    }
    @Test func nativeMeetingGenerationPreservesPersonalNotesAndExposesDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        var record = NativeMeeting(id: id, directory: root.appendingPathComponent("native-meetings/" + id.uuidString), title: "Meeting")
        record.notes = "Personal notes"
        record.segments = [NativeMeetingSegment(source: "microphone", start: 0, end: 1, text: "Launch Friday.")]
        let store = NativeMeetings(root: root.appendingPathComponent("native-meetings"))
        try await store.save(record)
        let model = NativeMeetingModel(directory: root)
        for index in 0..<20 {
            model.generateNotes(record, service: LocalNotes(generate: { _ in "Draft \(index)" }))
            for _ in 0..<500 {
                if model.generatingNotesID == nil { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(model.generatingNotesID == nil)
            #expect(try await model.generatedDraft(for: id) == "Draft \(index)")
            #expect(try await store.records().first?.notes == "Personal notes")
        }
        #expect(try await model.generatedDraft(for: UUID()).isEmpty)
    }
    @Test func cancelledAndStoppedJobsNeverSaveLateDrafts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), meetingID = "native:" + id.uuidString
        var meeting = NativeMeeting(id: id, directory: root.appendingPathComponent(id.uuidString), title: "Fixture")
        meeting.notes = "Personal notes"
        meeting.segments = [NativeMeetingSegment(source: "microphone", start: 0, end: 1, text: "The launch is Friday.")]
        let store = NativeMeetings(root: root.appendingPathComponent("native-meetings"))
        try await store.save(meeting)
        let gate = GenerationGate()
        let generation = NativeGeneration(directory: root, notes: { _, _ in await gate.wait() })
        func request(_ operation: String, _ payload: [String: String]) async throws -> [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: ["operation": operation, "payload": payload])
            let response = await generation.handle(data)
            return try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
        }
        for _ in 0..<20 {
            let response = try await request("notes.generate", ["meeting_id": meetingID])
            let job = try #require((response["result"] as? [String: Any])?["job_id"] as? String)
            while !(await gate.isWaiting()) { await Task.yield() }
            let busy = try await request("notes.generate", ["meeting_id": meetingID])
            #expect(busy["ok"] as? Bool == false)
            _ = try await request("generation.cancel", ["job_id": job])
            await gate.release()
            // Let the cancelled worker finish; a replacement must not overlap it.
            for _ in 0..<100 {
                let response = try await request("generation.status", ["job_id": job])
                if (response["result"] as? [String: Any])?["worker_active"] as? Bool == false { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            let status = try await request("generation.status", ["job_id": job])
            #expect((status["result"] as? [String: Any])?["state"] as? String == "cancelled")
        }
        let response = try await request("notes.generate", ["meeting_id": meetingID])
        #expect(response["ok"] as? Bool == true)
        while !(await gate.isWaiting()) { await Task.yield() }
        let shutdown = Task { await generation.stop() }
        // Admission rejection proves shutdown has begun before releasing late output.
        for _ in 0..<500 {
            let status = try await request("generation.status", ["job_id": "shutdown-probe"])
            if (status["error"] as? String) == "Generation is shutting down" { break }
            await Task.yield()
        }
        await gate.release(); await shutdown.value
        for _ in 0..<20 { await Task.yield() }
        #expect(try await LibraryEdits(root: root.appendingPathComponent("native-library-edits")).read(meetingID: meetingID).generatedNotes == nil)
        #expect(try await store.records().first?.notes == "Personal notes")
        let rejected = try await request("notes.generate", ["meeting_id": meetingID])
        #expect(rejected["ok"] as? Bool == false)
    }

    @Test func concurrentQuestionHistoriesDoNotOverwriteEachOther() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = MeetingAnswers(root: root), second = MeetingAnswers(root: root)
        for index in 0..<20 {
            async let a = first.append(meetingID: "meeting", question: "A \(index)", answer: MeetingAnswer(text: "A", quotes: []))
            async let b = second.append(meetingID: "meeting", question: "B \(index)", answer: MeetingAnswer(text: "B", quotes: []))
            _ = try await (a, b)
        }
        #expect(try await first.read(meetingID: "meeting").count == 40)
    }
}

@MainActor struct RemovedMeetingQuestionFeatureTests {
    @Test func questionOperationsAreNotExposedOrAccepted() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = NativeGeneration(directory: root)
        for operation in ["ask", "ask.library"] {
            #expect(!NativeGeneration.operations.contains(operation))
            let request = try JSONSerialization.data(withJSONObject: ["operation": operation, "payload": ["meeting_id":"synthetic", "question":"What was said?"]])
            let response = await service.handle(request)
            let reply = try JSONSerialization.jsonObject(with: response) as? [String: Any]
            #expect(reply?["ok"] as? Bool == false)
        }
        await service.stop()
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}
