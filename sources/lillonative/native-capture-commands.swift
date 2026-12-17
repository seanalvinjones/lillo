import Foundation

@MainActor
struct NativeMeetingCommands {
    var isRecording: () -> Bool
    var isTransitioning: () -> Bool
    var start: () async -> Void
    var stop: () async -> Void
    var error: () -> String?
    static func live() -> Self {
        Self(isRecording: { NativeMeetingModel.shared.activeID != nil },
             isTransitioning: { NativeMeetingModel.shared.starting || NativeMeetingModel.shared.stopping },
             start: { await NativeMeetingModel.shared.start() },
             stop: { await NativeMeetingModel.shared.stop() }, error: { NativeMeetingModel.shared.error })
    }
}

/// Command admission is synchronous; permission/capture work is asynchronous.
/// An acknowledgement never claims that recording or pasting has completed.
@MainActor
final class NativeCaptureCommands {
    private let recording: NativeRecordingModel
    private let meetings: NativeMeetingCommands
    private var dictationStart: Task<Void, Never>?
    private var meetingWork: Task<Void, Never>?
    private var meetingStarting = false
    private var stopped = false
    init(recording: NativeRecordingModel, meetings: NativeMeetingCommands) {
        self.recording = recording; self.meetings = meetings
    }

    var status: [String: Any] {
        recording.shortcutStatus.merging(["dictation_start_pending": dictationStart != nil,
         "meeting_command_pending": meetingWork != nil,
         "dictation_error": recording.error as Any? ?? NSNull(),
         "meeting_error": meetings.error() as Any? ?? NSNull()]) { _, current in current }
    }

    func request(_ operation: String) throws {
        guard !stopped else { throw Failure("Recording controls are shutting down") }
        switch operation {
        case "dictation.toggle", "dictation.toggle-polished":
            let start = operation == "dictation.toggle-polished" ? "dictation.start-polished" : "dictation.start"
            try request(recording.phase == .listening || dictationStart != nil ? "dictation.stop" : start)
        case "dictation.start", "dictation.start-polished":
            guard recording.phase == .idle, dictationStart == nil else { throw Failure("Dictation is already active or processing") }
            dictationStart = Task { [weak self] in
                guard let self else { return }
                defer { self.dictationStart = nil }
                guard !Task.isCancelled, !self.stopped else { return }
                await self.recording.start(automaticallyPaste: true, forcePolishing: operation == "dictation.start-polished")
            }
        case "dictation.stop":
            dictationStart?.cancel()
            recording.stop()
        case "dictation.cancel":
            dictationStart?.cancel()
            recording.cancel()
        case "meeting.toggle":
            try request(meetings.isRecording() || meetingStarting ? "meeting.stop" : "meeting.start")
        case "meeting.start":
            guard meetingWork == nil, !meetings.isRecording(), !meetings.isTransitioning() else { throw Failure("Meeting capture is already active or changing state") }
            meetingStarting = true
            meetingWork = Task { [weak self] in
                guard let self else { return }
                defer { self.meetingWork = nil; self.meetingStarting = false }
                guard !Task.isCancelled, !self.stopped else { return }
                await self.meetings.start()
            }
        case "meeting.stop":
            if meetingStarting { meetingWork?.cancel(); return }
            guard meetingWork == nil, !meetings.isTransitioning() else { throw Failure("Meeting capture is already changing state") }
            guard meetings.isRecording() else { return }
            meetingWork = Task { [weak self] in
                guard let self else { return }
                defer { self.meetingWork = nil }
                await self.meetings.stop()
            }
        default: throw Failure("Unsupported recording command")
        }
    }

    func shutdown() {
        stopped = true
        dictationStart?.cancel()
        if dictationStart != nil { recording.cancel() }
        if meetingStarting { meetingWork?.cancel() }
        // An already-started stop must finish saving its audio.
    }

    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
