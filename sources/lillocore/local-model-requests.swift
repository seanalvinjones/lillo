import Foundation

/// One app-owned HTTP inference request at a time. Interactive cleanup cancels
/// background generation before admission. Model preparation is never preempted;
/// callers fall back immediately while it finishes, without forming a queue.
public actor LocalModelRequests {
    public enum Kind: Sendable { case preparation, background, polishing }
    public static let shared = LocalModelRequests()
    private struct Active {
        let id: UUID
        let kind: Kind
        let task: Task<(Data, URLResponse), any Error>
    }
    /// Shared by every local request. Redirects are refused, so a program that
    /// takes over the local port cannot send a transcript to another address.
    public static let session = URLSession(configuration: .ephemeral, delegate: NoProviderRedirects(), delegateQueue: nil)
    private var active: Active?
    public typealias Transport = @Sendable (URLRequest, URLSession) async throws -> (Data, URLResponse)
    private let transport: Transport
    public init(transport: @escaping Transport = { request, session in try await session.data(for: request) }) {
        self.transport = transport
    }

    public func send(_ request: URLRequest, session: URLSession, kind: Kind) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        if let previous = active {
            guard kind == .polishing, previous.kind == .background || previous.task.isCancelled else { throw Busy() }
            previous.task.cancel()
            // The caller's polish deadline still bounds its wait. Do not submit
            // another request while the previous HTTP operation is winding down.
            _ = await previous.task.result
            if active?.id == previous.id { active = nil }
            try Task.checkCancellation()
            guard active == nil else { throw Busy() }
        }
        let id = UUID()
        let transport = transport
        let task = Task { try Task.checkCancellation(); return try await transport(request, session) }
        active = Active(id: id, kind: kind, task: task)
        defer { if active?.id == id { active = nil } }
        return try await withTaskCancellationHandler {
            let result: (Data, URLResponse)
            do { result = try await task.value }
            catch {
                if task.isCancelled, !Task.isCancelled { throw Preempted() }
                throw error
            }
            try Task.checkCancellation()
            return result
        } onCancel: { task.cancel() }
    }

    public struct Busy: LocalizedError {
        public var errorDescription: String? { "Local AI is already busy. Try again when the current task finishes." }
    }
    public struct Preempted: LocalizedError {
        public var errorDescription: String? { "Generation stopped to keep dictation responsive. Your saved notes are unchanged. Try generating again when dictation finishes." }
    }
}
