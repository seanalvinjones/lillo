import Foundation
import Darwin

public struct StreamingSpeechReply: Codable, Sendable {
    public let event: String
    public let text: String
    public let samples: Int
}

public protocol StreamingSpeechEngine: Sendable {
    func begin(_ id: UUID) async throws
    func feed(_ samples: [Float], for id: UUID) async throws -> String?
    func finish(_ id: UUID) async throws -> String
    func cancel(_ id: UUID) async
}

private final class HandyReplyLines: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private let continuation: AsyncThrowingStream<Data, any Error>.Continuation
    init(_ continuation: AsyncThrowingStream<Data, any Error>.Continuation) { self.continuation = continuation }
    func receive(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        guard !data.isEmpty else { continuation.finish(); return }
        pending.append(data)
        guard pending.count <= 4 * 1024 * 1024 else { continuation.finish(throwing: ReduxFailure.invalidResponse); return }
        while let end = pending.firstIndex(of: 10) {
            if case .dropped = continuation.yield(Data(pending[..<end])) {
                continuation.finish(throwing: ReduxFailure.invalidResponse); return
            }
            pending.removeSubrange(...end)
        }
    }
}

/// Owns a reusable Handy/transcribe.cpp process. Each feed is acknowledged with
/// the cumulative frame count; finalize is accepted only for the complete feed.
/// A timeout or cancellation terminates this owned worker, never another app.
public actor HandyStreamingTranscriber: StreamingSpeechEngine {
    private let executable: URL
    private let model: URL
    private let requestTimeout: Duration
    private let loadTimeout: Duration
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var responses: AsyncThrowingStream<Data, any Error>?
    private var preparation: Task<Void, any Error>?
    private var loaded = false
    private var generation = UUID()
    private var active: UUID?
    private var sent = 0
    private var busy = false
    private var idleTask: Task<Void, Never>?
    private var idleGeneration = UUID()
    private var idleTimeout: Duration?

    public init(executable: URL, model: URL, idleTimeout: Duration? = .seconds(120),
                requestTimeout: Duration = .seconds(30), loadTimeout: Duration = .seconds(90)) {
        self.executable = executable; self.model = model; self.idleTimeout = idleTimeout
        self.requestTimeout = requestTimeout; self.loadTimeout = loadTimeout
    }
    public var processID: Int32? { process?.isRunning == true ? process?.processIdentifier : nil }

    public func warmUp() async throws {
        if loaded { return }
        if let preparation { try await preparation.value; return }
        let task = Task { try await self.load() }
        preparation = task
        // A shutdown may already have replaced this load with a newer one.
        do { try await task.value; if preparation == task { preparation = nil }; scheduleIdleUnload() }
        catch { if preparation == task { preparation = nil }; throw error }
    }

    public func begin(_ id: UUID) async throws {
        try Task.checkCancellation()
        guard active == nil, !busy else { throw ReduxFailure.busy }
        idleTask?.cancel(); idleGeneration = UUID(); active = id; sent = 0
        do {
            try await withTaskCancellationHandler { try await warmUp() } onCancel: { Task { await self.cancel(id) } }
            try Task.checkCancellation()
        }
        catch { cancel(id); throw error }
        guard active == id, !busy, loaded else { throw ReduxFailure.busy }
        let reply = try await command(["operation": "begin"], for: id)
        guard reply.event == "begun", reply.samples == 0 else { shutdown(); throw ReduxFailure.invalidResponse }
    }

    public func feed(_ samples: [Float], for id: UUID) async throws -> String? {
        guard !samples.isEmpty, samples.count <= 32_000, samples.allSatisfy({ $0.isFinite }) else { throw ReduxFailure.invalidResponse }
        let expected = sent + samples.count
        let reply = try await command(["operation": "feed", "samples": samples], for: id)
        guard ["partial", "fed"].contains(reply.event), reply.samples == expected else { shutdown(); throw ReduxFailure.invalidResponse }
        sent = expected
        return reply.event == "partial" ? reply.text : nil
    }

    public func finish(_ id: UUID) async throws -> String {
        let reply = try await command(["operation": "finalize"], for: id)
        guard reply.event == "final", reply.samples == sent, sent > 0 else { shutdown(); throw ReduxFailure.invalidResponse }
        active = nil; sent = 0; scheduleIdleUnload()
        return reply.text
    }

    public func cancel(_ id: UUID) { if active == id { shutdown() } }
    public func setIdleTimeout(_ value: Duration?) { idleTimeout = value; scheduleIdleUnload() }
    public func unloadIfIdle() { if active == nil, !busy, preparation == nil { shutdown() } }

    public func shutdown() {
        generation = UUID(); idleGeneration = UUID()
        idleTask?.cancel(); idleTask = nil
        preparation?.cancel(); preparation = nil
        output?.readabilityHandler = nil
        try? input?.close(); try? output?.close()
        if let owned = process, owned.isRunning {
            owned.terminate()
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .milliseconds(300))
                if owned.isRunning { kill(owned.processIdentifier, SIGKILL) }
            }
        }
        process = nil; input = nil; output = nil; responses = nil; loaded = false; active = nil; sent = 0
    }

    private func scheduleIdleUnload() {
        idleTask?.cancel(); idleGeneration = UUID()
        guard active == nil, loaded, let delay = idleTimeout else { return }
        let token = idleGeneration
        idleTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.expire(token)
        }
    }
    private func expire(_ token: UUID) { if token == idleGeneration, active == nil, !busy { shutdown() } }

    private func load() async throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path), FileManager.default.fileExists(atPath: model.path) else { throw ReduxFailure.unavailable }
        let token = generation
        let owned = Process(), inPipe = Pipe(), outPipe = Pipe()
        owned.executableURL = executable; owned.arguments = [model.path]
        owned.environment = PrivateFiles.helperEnvironment()
        owned.standardInput = inPipe; owned.standardOutput = outPipe; owned.standardError = FileHandle.nullDevice
        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream(bufferingPolicy: .bufferingOldest(8))
        let decoder = HandyReplyLines(continuation)
        outPipe.fileHandleForReading.readabilityHandler = { decoder.receive($0.availableData) }
        do { try owned.run() }
        catch { outPipe.fileHandleForReading.readabilityHandler = nil; throw error }
        process = owned; input = inPipe.fileHandleForWriting; output = outPipe.fileHandleForReading; responses = stream
        do {
            let reply = try await receive(timeout: loadTimeout)
            try Task.checkCancellation()
            guard generation == token, reply.event == "ready" else { throw ReduxFailure.invalidResponse }
            loaded = true
        } catch { if generation == token { shutdown() }; throw error }
    }

    private func command(_ body: [String: Any], for id: UUID) async throws -> StreamingSpeechReply {
        try Task.checkCancellation()
        guard active == id, !busy, let input else { throw ReduxFailure.stopped }
        busy = true
        defer { busy = false }
        let token = generation
        do {
            var bytes = try JSONSerialization.data(withJSONObject: body); bytes.append(10)
            let payload = bytes
            return try await withTaskCancellationHandler {
                // Pipe writes must not block the app's executor if the worker stalls.
                let writer = Task.detached(priority: .userInitiated) { try input.write(contentsOf: payload) }
                defer { writer.cancel() }
                let reply = try await receive(timeout: requestTimeout)
                try await writer.value
                try Task.checkCancellation()
                guard active == id, generation == token else { throw CancellationError() }
                return reply
            } onCancel: {
                Task { await self.cancel(id) }
            }
        } catch { if generation == token { shutdown() }; throw error }
    }

    private func receive(timeout: Duration) async throws -> StreamingSpeechReply {
        guard let responses else { throw ReduxFailure.stopped }
        let data = try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                var iterator = responses.makeAsyncIterator()
                guard let value = try await iterator.next() else { throw ReduxFailure.stopped }
                return value
            }
            group.addTask { try await Task.sleep(for: timeout); throw ReduxFailure.timedOut }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw ReduxFailure.stopped }
            return value
        }
        return try JSONDecoder().decode(StreamingSpeechReply.self, from: data)
    }
}
