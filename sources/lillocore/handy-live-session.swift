import Foundation

public struct StreamingRecognitionResult: Sendable {
    public let text: String?
    public let fallbackReason: String?
    public let inputFrames: Int64
    public let outputFrames: Int
}

private final class StreamingStopSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func stop() { lock.lock(); value = true; lock.unlock() }
    var stopped: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// Drains every microphone frame once, converts continuously, and flushes only
/// after capture has stopped. The rolling preview is a bounded transport, not a
/// transcript source. Any overrun means batch recovery from the full archive.
public final class HandyLiveSession: Sendable {
    public let id: UUID
    private let signal = StreamingStopSignal()
    private let engine: any StreamingSpeechEngine
    public let completion: Task<StreamingRecognitionResult, Never>

    public init(id: UUID, ring: RollingAudioPreview, engine: any StreamingSpeechEngine,
                predecessor: HandyLiveSession? = nil,
                onPartial: @escaping @Sendable (String) async -> Void = { _ in }) {
        self.id = id; self.engine = engine
        let signal = signal
        completion = Task.detached(priority: .userInitiated) {
            if let predecessor { _ = await predecessor.completion.value }
            var cursor: Int64 = 0, outputFrames = 0
            do {
                try Task.checkCancellation()
                try await engine.begin(id)
                var converter: StreamingResampler?
                var sampleRate: Double?
                while true {
                    try Task.checkCancellation()
                    // Read stop before the snapshot. If stop changes afterwards,
                    // one more iteration includes the microphone's final tail.
                    let finishing = signal.stopped
                    guard let snapshot = ring.frames(after: cursor) else {
                        throw ReduxFailure.helper("Streaming audio buffer overran; using the complete recording.")
                    }
                    if converter == nil {
                        converter = try StreamingResampler(inputRate: snapshot.sampleRate)
                        sampleRate = snapshot.sampleRate
                    }
                    guard sampleRate == snapshot.sampleRate, let converter else { throw RecordingFailure.invalidFormat }
                    var converted = try converter.append(snapshot.samples)
                    cursor = snapshot.endFrame
                    if finishing { converted += try converter.finish() }
                    for start in stride(from: 0, to: converted.count, by: 3200) {
                        try Task.checkCancellation()
                        let chunk = Array(converted[start..<min(start + 3200, converted.count)])
                        if let partial = try await engine.feed(chunk, for: id) { await onPartial(partial) }
                        outputFrames += chunk.count
                    }
                    if finishing {
                        let text = try await engine.finish(id).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { throw ReduxFailure.helper("Streaming returned no text; using the complete recording.") }
                        try Task.checkCancellation()
                        return StreamingRecognitionResult(text: text, fallbackReason: nil, inputFrames: cursor, outputFrames: outputFrames)
                    }
                    try await Task.sleep(for: .milliseconds(80))
                }
            } catch {
                await engine.cancel(id)
                return StreamingRecognitionResult(text: nil, fallbackReason: error.localizedDescription,
                                                  inputFrames: cursor, outputFrames: outputFrames)
            }
        }
    }
    /// Call only after the microphone has stopped and committed its final buffer.
    public func finish() async -> StreamingRecognitionResult {
        signal.stop()
        return await withTaskCancellationHandler { await completion.value } onCancel: { self.cancel() }
    }
    public func cancel() {
        completion.cancel()
        Task { await engine.cancel(id) }
    }
}
