import Foundation

/// One native model owner for meeting chunks and dictation. Each chunk yields
/// its place so a whole meeting does not monopolize the recognizer.
public actor RecognitionQueue {
    private var backend: ReduxTranscriber
    private var switching = false
    private var stopped = false
    private var tail: Task<Void, Never>?
    private var tasks: [UUID: Task<String, any Error>] = [:]
    private var started: Set<UUID> = []
    private var retainers: Set<UUID> = []
    public init(backend: ReduxTranscriber) { self.backend = backend }
    public func transcribe(floatAudio: URL, finishCurrentOnCancellation: Bool = false) async throws -> String {
        let backend = backend
        return try await enqueue(finishCurrentOnCancellation: finishCurrentOnCancellation) { try await backend.transcribe(floatAudio: floatAudio) }
    }
    public func warmUp(timeout: Duration = .seconds(120), progress: (@Sendable (ModelPreparationProgress) async -> Void)? = nil) async throws {
        let backend = backend
        _ = try await enqueue { try await backend.warmUp(timeout: timeout, progress: progress); return "" }
    }
    public func unloadIfIdle() async {
        guard !stopped, !switching, tasks.isEmpty, retainers.isEmpty else { return }
        await backend.shutdown()
    }
    public func shutdown() async {
        stopped = true
        retainers.removeAll()
        for task in tasks.values { task.cancel() }
        await backend.shutdown()
    }
    private func enqueue(finishCurrentOnCancellation: Bool = false, _ run: @escaping @Sendable () async throws -> String) async throws -> String {
        try Task.checkCancellation()
        guard !stopped else { throw ReduxFailure.stopped }
        guard !switching else { throw ReduxFailure.busy }
        let previous = tail, id = UUID()
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            started.insert(id)
            return try await run()
        }
        tasks[id] = task
        tail = Task { _ = try? await task.value }
        defer { tasks[id] = nil; started.remove(id) }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: {
            if finishCurrentOnCancellation { Task { await self.cancelIfWaiting(id) } }
            else { task.cancel() }
        })
    }
    public func replaceBackend(_ next: ReduxTranscriber) async throws {
        guard !stopped else { throw ReduxFailure.stopped }
        guard tasks.isEmpty, retainers.isEmpty, !switching else { throw ReduxFailure.busy }
        switching = true
        defer { switching = false }
        await backend.shutdown()
        backend = next
    }
    private func cancelIfWaiting(_ id: UUID) { if !started.contains(id) { tasks[id]?.cancel() } }
    public func setIdleTimeout(_ timeout: Duration?) async { await backend.setIdleTimeout(timeout) }
    public func retainModel(for id: UUID) async {
        guard !stopped else { return }
        retainers.insert(id)
        await backend.retainModel(for: id)
        if stopped || !retainers.contains(id) { await backend.releaseModel(for: id) }
    }
    public func releaseModel(for id: UUID) async {
        retainers.remove(id)
        await backend.releaseModel(for: id)
    }
}
