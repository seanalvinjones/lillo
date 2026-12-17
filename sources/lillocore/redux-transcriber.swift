import Foundation
import Darwin

public struct ModelPreparationProgress: Codable, Sendable, Equatable {
    public let phase: String
    public let completed: Int?
    public let total: Int?
    public var isValid: Bool {
        guard ["checking", "downloading", "preparing"].contains(phase) else { return false }
        if phase == "downloading" {
            guard let completed, let total else { return false }
            return completed >= 0 && total >= completed && total <= 100_000
        }
        return completed == nil && total == nil
    }
}

public struct SpeakerTurn: Codable, Sendable, Equatable {
    public let speaker: String
    public let start: Double
    public let end: Double
    public let quality: Double
}

public enum ReduxFailure: Error, LocalizedError {
    case busy, unavailable, stopped, timedOut, invalidResponse, helper(String)
    public var errorDescription: String? {
        switch self {
        case .busy: "The speech model is already processing another request."
        case .unavailable: "The speech model helper is unavailable."
        case .stopped: "The speech model stopped before returning a result."
        case .timedOut: "The speech model did not respond within its time limit. First-time model preparation may require additional time."
        case .invalidResponse: "The speech model returned an invalid response."
        case .helper(let message): message
        }
    }
}

private final class ReduxLines: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private let continuation: AsyncThrowingStream<Data, any Error>.Continuation
    init(_ continuation: AsyncThrowingStream<Data, any Error>.Continuation) { self.continuation = continuation }
    func receive(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !data.isEmpty else { continuation.finish(); return }
        pending.append(data)
        guard pending.count <= 4 * 1024 * 1024 else {
            continuation.finish(throwing: ReduxFailure.invalidResponse)
            return
        }
        while let end = pending.firstIndex(of: 10) {
            continuation.yield(Data(pending[..<end]))
            pending.removeSubrange(...end)
        }
    }
}

/// Owns one reusable Swift Redux helper. Only one recognition runs at a time.
/// Cancelling kills this owned helper so old inference cannot queue behind a new session.
public actor ReduxTranscriber {
    private let executable: URL
    private let models: URL
    private let variant: String
    private let languageProvider: @Sendable () -> String
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var responses: AsyncThrowingStream<Data, any Error>?
    private var loaded = false
    private var busy = false
    private var idleUnload: Task<Void, Never>?
    private var idleGeneration = UUID()
    private var idleTimeout: Duration?
    private var retainers: Set<UUID> = []

    public init(executable: URL, models: URL, variant: String = "redux", idleTimeout: Duration? = .seconds(300), languageProvider: @escaping @Sendable () -> String = { "auto" }) {
        self.executable = executable; self.models = models; self.variant = variant; self.idleTimeout = idleTimeout; self.languageProvider = languageProvider
    }

    public func transcribe(floatAudio: URL, timeout: Duration = .seconds(120)) async throws -> String {
        guard !busy else { throw ReduxFailure.busy }
        idleUnload?.cancel()
        busy = true
        defer { busy = false; scheduleIdleUnload() }
        do {
            try Task.checkCancellation()
            let recognitionLanguage = variant == "sensevoice" ? languageProvider() : nil
            try await ensureLoaded(timeout: timeout)
            var body = ["operation": "transcribe", "audio_path": floatAudio.path]
            if let recognitionLanguage { body["language"] = recognitionLanguage }
            let reply = try await request(body, timeout: timeout)
            guard let text = reply["text"] as? String else { throw ReduxFailure.invalidResponse }
            return text
        } catch {
            shutdown()
            throw error
        }
    }

    public func warmUp(timeout: Duration = .seconds(120), progress: (@Sendable (ModelPreparationProgress) async -> Void)? = nil) async throws {
        guard !busy else { throw ReduxFailure.busy }
        idleUnload?.cancel(); busy = true
        defer { busy = false; scheduleIdleUnload() }
        do { try await ensureLoaded(timeout: timeout, progress: progress) }
        catch { shutdown(); throw error }
    }

    public func diarize(audio: URL, timeout: Duration = .seconds(600)) async throws -> [SpeakerTurn] {
        guard variant == "diarizer" else { throw ReduxFailure.unavailable }
        guard !busy else { throw ReduxFailure.busy }
        idleUnload?.cancel(); busy = true
        defer { busy = false; scheduleIdleUnload() }
        do {
            try Task.checkCancellation()
            try await ensureLoaded(timeout: timeout)
            let reply = try await request(["operation": "diarize", "audio_path": audio.path], timeout: timeout)
            guard let values = reply["turns"] as? [[String: Any]], values.count <= 100_000 else { throw ReduxFailure.invalidResponse }
            let turns = try JSONDecoder().decode([SpeakerTurn].self, from: JSONSerialization.data(withJSONObject: values))
            guard turns.allSatisfy({ !$0.speaker.isEmpty && $0.speaker.utf8.count <= 100 &&
                $0.start.isFinite && $0.end.isFinite && $0.quality.isFinite && $0.start >= 0 && $0.end > $0.start }) else {
                throw ReduxFailure.invalidResponse
            }
            return turns.sorted { ($0.start, $0.end, $0.speaker) < ($1.start, $1.end, $1.speaker) }
        } catch {
            shutdown()
            throw error
        }
    }

    private func ensureLoaded(timeout: Duration, progress: (@Sendable (ModelPreparationProgress) async -> Void)? = nil) async throws {
        try Task.checkCancellation()
        if process == nil { try launch() }
        if !loaded {
            let reply = try await receive(timeout: timeout, progress: progress)
            guard reply["ready"] as? Bool == true else { throw ReduxFailure.invalidResponse }
            loaded = true
        }
    }

    public func shutdown() {
        idleGeneration = UUID()
        idleUnload?.cancel(); idleUnload = nil
        output?.readabilityHandler = nil
        try? input?.close()
        try? output?.close()
        if let process, process.isRunning {
            process.terminate()
            // Keep the Process identity, not a bare PID that might be reused.
            // A stalled Core ML helper must not retain its model indefinitely.
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .milliseconds(250))
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        input = nil; output = nil; process = nil; responses = nil; loaded = false
    }

    private func scheduleIdleUnload() {
        idleGeneration = UUID()
        idleUnload?.cancel(); idleUnload = nil
        guard process != nil, !busy, retainers.isEmpty, let delay = idleTimeout else { return }
        let token = idleGeneration
        idleUnload = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.unloadIfIdle(token)
        }
    }

    private func unloadIfIdle(_ token: UUID) { if token == idleGeneration && !busy && retainers.isEmpty { shutdown() } }

    public func setIdleTimeout(_ timeout: Duration?) { idleTimeout = timeout; scheduleIdleUnload() }
    public func retainModel(for id: UUID) { retainers.insert(id); idleGeneration = UUID(); idleUnload?.cancel(); idleUnload = nil }
    public func releaseModel(for id: UUID) {
        guard retainers.remove(id) != nil else { return }
        scheduleIdleUnload()
    }

    private func launch() throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw ReduxFailure.unavailable }
        // First-use model downloads also need a destination on ordinary warm-up,
        // not only after changing the model in Settings.
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = executable
        var environment = ProcessInfo.processInfo.environment
        environment["LILLO_REDUX_MODEL_DIR"] = models.path
        environment["LILLO_ASR_PROGRESS"] = "1"
        environment["LILLO_ASR_VARIANT"] = variant
        process.environment = environment
        let inputPipe = Pipe(), outputPipe = Pipe()
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        // The helper's protocol carries errors; don't retain unbounded diagnostic output.
        process.standardError = FileHandle.nullDevice
        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        let decoder = ReduxLines(continuation)
        outputPipe.fileHandleForReading.readabilityHandler = { handle in
            decoder.receive(handle.availableData)
        }
        do { try process.run() }
        catch { outputPipe.fileHandleForReading.readabilityHandler = nil; throw error }
        self.process = process
        input = inputPipe.fileHandleForWriting
        output = outputPipe.fileHandleForReading
        responses = stream
    }

    private func request(_ body: [String: String], timeout: Duration) async throws -> [String: Any] {
        guard let input else { throw ReduxFailure.stopped }
        var data = try JSONSerialization.data(withJSONObject: body)
        data.append(10)
        try input.write(contentsOf: data)
        return try await receive(timeout: timeout)
    }

    private func receive(timeout: Duration, progress: (@Sendable (ModelPreparationProgress) async -> Void)? = nil) async throws -> [String: Any] {
        guard let responses else { throw ReduxFailure.stopped }
        let reply: Data = try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                var iterator = responses.makeAsyncIterator()
                while let next = try await iterator.next() {
                    let object = try JSONSerialization.jsonObject(with: next) as? [String: Any]
                    if let value = object?["progress"] {
                        let update = try JSONDecoder().decode(ModelPreparationProgress.self, from: JSONSerialization.data(withJSONObject: value))
                        guard update.isValid else { throw ReduxFailure.invalidResponse }
                        await progress?(update)
                        continue
                    }
                    return next
                }
                throw ReduxFailure.stopped
            }
            group.addTask { try await Task.sleep(for: timeout); throw ReduxFailure.timedOut }
            defer { group.cancelAll() }
            guard let reply = try await group.next() else { throw ReduxFailure.stopped }
            return reply
        }
        try Task.checkCancellation()
        guard let object = try JSONSerialization.jsonObject(with: reply) as? [String: Any] else { throw ReduxFailure.invalidResponse }
        if let error = object["error"] as? String { throw ReduxFailure.helper(error) }
        return object
    }
}
