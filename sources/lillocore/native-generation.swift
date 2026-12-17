import Foundation

/// Long local completions never occupy the short control socket handler.
public actor NativeGeneration {
    public static let operations: Set<String> = ["notes.generate", "generation.status", "generation.cancel"]
    public typealias Notes = @Sendable (String, MeetingNoteTemplate) async throws -> String
    private struct Job {
        var state = "running"
        var output: Data?
        var error: String?
        var task: Task<Void, Never>?
        var deadline: Task<Void, Never>?
    }
    private let library: LibraryStore
    private let meetings: NativeMeetings
    private let edits: LibraryEdits
    private let answers: MeetingAnswers
    private let notes: Notes
    private let questions: LocalQuestions
    private let libraryQuestions: LibraryQuestions
    private var jobs: [String: Job] = [:]
    private var order: [String] = []
    private var stopped = false
    public init(directory: URL = LibraryStore.productionDirectory,
                notes: @escaping Notes = { text, template in try await LocalNotes(template: template).notes(from: text) },
                questions: LocalQuestions = LocalQuestions()) {
        library = LibraryStore(directory: directory)
        meetings = NativeMeetings(root: directory.appendingPathComponent("native-meetings"))
        edits = LibraryEdits(root: directory.appendingPathComponent("native-library-edits"))
        answers = MeetingAnswers(root: directory.appendingPathComponent("native-meeting-answers"))
        self.notes = notes; self.questions = questions
        libraryQuestions = LibraryQuestions(directory: directory, questions: questions)
    }

    public func handle(_ data: Data) -> Data {
        do {
            try Task.checkCancellation()
            guard !stopped else { throw Failure("Generation is shutting down") }
            guard let request = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let operation = request["operation"] as? String,
                  let payload = request["payload"] as? [String: Any] else { throw Failure("Invalid generation request") }
            if operation == "generation.status" || operation == "generation.cancel" {
                let id = try text(payload, "job_id", maximum: 36)
                guard var job = jobs[id] else { throw Failure("Generation job not found") }
                if operation == "generation.cancel", job.state == "running" {
                    job.task?.cancel(); job.state = "cancelled"; jobs[id] = job
                }
                var result: [String: Any] = ["job_id": id, "state": job.state, "worker_active": job.task != nil]
                if let output = job.output { result["result"] = try JSONSerialization.jsonObject(with: output) }
                if let error = job.error { result["error"] = error }
                return response(result)
            }
            guard operation == "notes.generate" else { throw Failure("Unsupported generation operation") }
            guard !jobs.values.contains(where: { $0.task != nil }) else { throw Failure("A local generation job is already running") }
            let meetingID = operation == "ask.library" ? "" : try text(payload, "meeting_id", maximum: 500)
            let template = MeetingNoteTemplate(rawValue: payload["template"] as? String ?? "general")
            guard let template else { throw Failure("Unknown notes template") }
            let question = operation != "notes.generate" ? try text(payload, "question", maximum: 2000) : ""
            let id = UUID().uuidString
            jobs[id] = Job(); order.append(id)
            while order.count > 32 { jobs.removeValue(forKey: order.removeFirst()) }
            jobs[id]?.task = Task { await self.run(id: id, meetingID: meetingID, operation: operation, template: template, question: question) }
            jobs[id]?.deadline = Task {
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                self.expire(id)
            }
            return response(["job_id": id, "state": "running", "native_generation": true])
        } catch { return failure(error) }
    }

    public func stop() async {
        stopped = true
        let workers = order.compactMap { jobs[$0]?.task }
        for id in order where jobs[id]?.task != nil {
            jobs[id]?.task?.cancel(); jobs[id]?.deadline?.cancel(); jobs[id]?.state = "cancelled"
        }
        for worker in workers { await worker.value }
    }

    private func expire(_ id: String) {
        guard jobs[id]?.state == "running" else { return }
        jobs[id]?.task?.cancel(); jobs[id]?.state = "failed"
        jobs[id]?.error = "Local generation exceeded five minutes"
    }

    private func run(id: String, meetingID: String, operation: String, template: MeetingNoteTemplate, question: String) async {
        defer { jobs[id]?.task = nil; jobs[id]?.deadline?.cancel(); jobs[id]?.deadline = nil }
        do {
            if operation == "ask.library" {
                let answer = try await libraryQuestions.answer(question)
                try Task.checkCancellation()
                guard !stopped, jobs[id]?.state == "running" else { return }
                jobs[id]?.output = try JSONEncoder().encode(answer)
                jobs[id]?.state = "complete"
                return
            }
            var meetingID = meetingID
            let transcript: String
            if meetingID.hasPrefix("native:") {
                guard let uuid = UUID(uuidString: String(meetingID.dropFirst(7))),
                      let meeting = try await meetings.records().first(where: { $0.id == uuid }) else { throw Failure("Native meeting not found") }
                transcript = meeting.transcript
                meetingID = "native:" + uuid.uuidString
            } else {
                guard try await library.containsMeeting(id: meetingID) else { throw Failure("Meeting not found") }
                transcript = try await library.transcript(meetingID: meetingID)
            }
            try Task.checkCancellation()
            guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure("No saved transcript is available") }
            let output: Data
            if operation == "notes.generate" {
                let generated = try await notes(transcript, template)
                try Task.checkCancellation()
                guard !stopped, jobs[id]?.state == "running" else { throw CancellationError() }
                guard !generated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, generated.utf8.count <= 1_000_000 else { throw Failure("Empty or oversized generated notes") }
                // Draft only: never replace personal notes, including edits made during inference.
                try await edits.update(meetingID: meetingID, generatedNotes: generated)
                output = try JSONSerialization.data(withJSONObject: ["meeting_id": meetingID, "enhanced_notes": generated, "template": template.rawValue])
            } else {
                let answer = try await questions.answer(question, transcript: transcript)
                try Task.checkCancellation()
                guard !stopped, jobs[id]?.state == "running" else { throw CancellationError() }
                try await answers.append(meetingID: meetingID, question: question, answer: answer)
                output = try JSONSerialization.data(withJSONObject: ["meeting_id": meetingID, "answer": answer.text, "quotes": answer.quotes])
            }
            guard jobs[id]?.state == "running" else { return }
            jobs[id]?.output = output; jobs[id]?.state = "complete"
        } catch {
            guard jobs[id]?.state == "running" else { return }
            jobs[id]?.state = error is CancellationError ? "cancelled" : "failed"
            jobs[id]?.error = error.localizedDescription
        }
    }
    private func text(_ payload: [String: Any], _ key: String, maximum: Int) throws -> String {
        guard let value = payload[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.utf8.count <= maximum else { throw Failure("Invalid \(key)") }
        return value
    }
    private func response(_ result: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["ok": true, "result": result])) ?? Data()
    }
    private func failure(_ error: Error) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": error.localizedDescription])) ?? Data()
    }
    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
