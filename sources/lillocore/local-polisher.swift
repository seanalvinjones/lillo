import Foundation

public struct PolishResult: Sendable {
    public let text: String
    public let usedFallback: Bool
}

/// Local-only Ollama cleanup. A deadline cancels its request; every fallback
/// retains the complete input. Cancellation by the caller never produces paste text.
public struct LocalPolisher: Sendable {
    public static let keepAlive = "15m"
    // UTF-8 bytes conservatively bound tokens; allow comparable output space.
    // Short dictation avoids Ollama's large default KV cache without clipping long input.
    public static func options(system: String, input: String) throws -> [String: Int] {
        let needed = system.utf8.count + 2 * input.utf8.count + 1024
        guard let context = [4096, 8192, 16384, 32768].first(where: { $0 >= needed }) else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        return ["temperature": 0, "num_ctx": context]
    }
    public typealias Generate = @Sendable (String) async throws -> String
    private let generate: Generate

    public init(generate: @escaping Generate) { self.generate = generate }

    /// Preparation is separate from the user's short cleanup budget. An empty
    /// prompt loads the local model without sending dictation or generating text.
    public static func warmUp(model: String = "qwen3:4b-instruct", instructions: String? = nil, session: URLSession = .shared, requests: LocalModelRequests = .shared) async throws {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/generate")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "prompt": "", "stream": false,
            "think": false, "keep_alive": keepAlive, "options": ["num_ctx": 4096]
        ])
        let (_, response) = try await requests.send(request, session: session, kind: .preparation)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        if let instructions {
            // Populate the reusable prompt prefix before release. This contains
            // instructions only, never microphone audio or a partial transcript.
            // Interactive polish may preempt this single-token preparation.
            let substituted = instructions.contains("${output}")
            let system = (substituted ? PolishingPrompt.standard.prompt : instructions)
            let prompt = substituted ? instructions.replacingOccurrences(of: "${output}", with: "") : " "
            var options = try Self.options(system: system, input: prompt)
            options["num_predict"] = 1
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": model, "system": system, "prompt": prompt,
                "stream": false, "think": false, "keep_alive": keepAlive, "options": options
            ])
            _ = try await requests.send(request, session: session, kind: .background)
        }
    }

    public init(model: String = "qwen3:4b-instruct", session: URLSession = .shared, instructions: String? = nil, requests: LocalModelRequests = .shared) {
        self.generate = { input in
            var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/generate")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 4
            let template = instructions ?? PolishingPrompt.standard.prompt
            let usesPlaceholder = template.contains("${output}")
            // Legacy templates include their own Transcript section. Substitute
            // the actual speech there; a prose placeholder can itself be polished.
            let userText = PolishingPrompt.userInstructions(usesPlaceholder ? template.replacingOccurrences(of: "${output}", with: input) : input, input: input)
            let systemText = PolishingPrompt.systemInstructions(usesPlaceholder ? PolishingPrompt.standard.prompt : template, input: input)
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": model, "stream": false, "think": false, "keep_alive": Self.keepAlive,
                "system": systemText,
                "prompt": userText, "options": try Self.options(system: systemText, input: userText)
            ])
            let (data, response) = try await requests.send(request, session: session, kind: .polishing)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            struct Reply: Decodable { let response: String; let done_reason: String? }
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard reply.done_reason != "length" else { throw URLError(.dataLengthExceedsMaximum) }
            return reply.response
        }
    }

    public func polish(_ input: String, budget: Duration? = nil) async throws -> PolishResult {
        try Task.checkCancellation()
        let limit = budget ?? DictationSession.polishingBudget(wordCount: input.split(whereSeparator: \.isWhitespace).count)
        let race = PolishDeadline()
        // A structured task group waits for every child to exit, including a
        // cancelled HTTP request. The user-facing deadline must not join it.
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.install(continuation)
                let request = Task {
                    do {
                        try Task.checkCancellation()
                        race.finish(.success(try await generate(input)))
                    } catch is CancellationError { race.finish(.failure(CancellationError())) }
                    catch { race.finish(.success(nil)) }
                }
                let deadline = Task {
                    do { try await Task.sleep(for: limit); race.finish(.success(nil)) }
                    catch { /* Losing timer was cancelled. */ }
                }
                race.install(tasks: [request, deadline])
            }
        } onCancel: { race.finish(.failure(CancellationError())) }
        try Task.checkCancellation()
        let text = result?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let text, !text.isEmpty { return PolishResult(text: text, usedFallback: false) }
        return PolishResult(text: input, usedFallback: true)
    }
}

/// Exactly one winner, including cancellation before continuation/task setup.
/// Never hold the lock while resuming a continuation or cancelling a task.
private final class PolishDeadline: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: Result<String?, any Error>?
    private var continuation: CheckedContinuation<String?, any Error>?
    private var tasks: [Task<Void, Never>] = []

    func install(_ continuation: CheckedContinuation<String?, any Error>) {
        lock.lock()
        let result = outcome
        if result == nil { self.continuation = continuation }
        lock.unlock()
        if let result { continuation.resume(with: result) }
    }

    func install(tasks: [Task<Void, Never>]) {
        lock.lock()
        let finished = outcome != nil
        if !finished { self.tasks = tasks }
        lock.unlock()
        if finished { tasks.forEach { $0.cancel() } }
    }

    func finish(_ result: Result<String?, any Error>) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        outcome = result
        let continuation = continuation, tasks = tasks
        self.continuation = nil; self.tasks = []
        lock.unlock()
        tasks.forEach { $0.cancel() }
        continuation?.resume(with: result)
    }
}
