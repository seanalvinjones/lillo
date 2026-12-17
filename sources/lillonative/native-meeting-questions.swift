import SwiftUI
import LilloCore

@MainActor
final class MeetingQuestionsModel: ObservableObject {
    @Published var entries: [MeetingQuestionRecord] = []
    @Published var busy = false
    @Published var error: String?
    private let store: MeetingAnswers
    private var work: Task<Void, Never>?
    private var generation = 0

    init(root: URL = LibraryStore.productionDirectory.appendingPathComponent("native-meeting-answers")) {
        store = MeetingAnswers(root: root)
    }
    func load(_ meetingID: String) async {
        work?.cancel(); generation += 1
        let revision = generation
        busy = false; entries = []; error = nil
        do {
            let saved = try await store.read(meetingID: meetingID)
            guard revision == generation, !Task.isCancelled else { return }
            entries = saved
        } catch { if revision == generation { self.error = error.localizedDescription } }
    }
    func ask(meetingID: String, question: String, transcript: String, using service: LocalQuestions = LocalQuestions()) async {
        guard !busy, !Task.isCancelled else { return }
        generation += 1
        let revision = generation
        busy = true; error = nil
        let task = Task {
            defer { if revision == generation { busy = false; work = nil } }
            do {
                let answer = try await service.answer(question, transcript: transcript)
                try Task.checkCancellation()
                guard revision == generation else { return }
                let saved = try await store.append(meetingID: meetingID, question: question, answer: answer)
                guard revision == generation else { return }
                entries = saved
            } catch {
                if revision == generation, !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        work = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
    func refresh(_ meetingID: String) async {
        guard !busy, !Task.isCancelled else { return }
        let revision = generation
        do {
            let saved = try await store.read(meetingID: meetingID)
            guard revision == generation, !busy, !Task.isCancelled else { return }
            entries = saved
        } catch {
            if revision == generation, !busy, !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
    func cancel() { work?.cancel() }
}

struct MeetingQuestionsView: View {
    let meetingID: String
    let transcript: String
    @StateObject private var model: MeetingQuestionsModel
    @State private var question = ""
    @State private var expanded = false

    init(meetingID: String, transcript: String, model: MeetingQuestionsModel? = nil, initiallyExpanded: Bool = false) {
        self.meetingID = meetingID
        self.transcript = transcript
        _model = StateObject(wrappedValue: model ?? MeetingQuestionsModel())
        _expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        DisclosureGroup("Ask this meeting", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Answers use saved transcript excerpts and run locally. Check the supporting quotes before relying on an answer.")
                    .font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                HStack(alignment: .firstTextBaseline) {
                    TextField("Ask a question", text: $question, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...4).disabled(model.busy)
                    if model.busy {
                        ProgressView().controlSize(.small)
                        Button("Cancel", systemImage: "xmark") { model.cancel() }
                    } else {
                        Button("Ask", systemImage: "arrow.up") { ask() }
                            .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || transcript.isEmpty)
                    }
                }.buttonStyle(NativeBorderlessButtonStyle())
                NativeDivider()
                if let error = model.error { Text(error).font(NativeTypography.body(13)).foregroundStyle(.orange).textSelection(.enabled) }
                ForEach(model.entries.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 9) {
                        Text(entry.question).font(NativeTypography.body(14, weight: .medium))
                        Text(entry.answer.text).textSelection(.enabled)
                        ForEach(Array(entry.answer.quotes.enumerated()), id: \.offset) { _, quote in
                            Text("“\(quote)”").font(NativeTypography.body(13)).foregroundStyle(.lilloSecondary).textSelection(.enabled)
                                .padding(.leading, 12)
                                .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 2) }
                        }
                    }.padding(.vertical, 6)
                }
            }.padding(.top, 12)
        }
        .task(id: meetingID) {
            await model.load(meetingID)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                await model.refresh(meetingID)
            }
        }
        .onDisappear { model.cancel() }
    }
    private func ask() {
        let question = question, transcript = transcript, id = meetingID
        Task { await model.ask(meetingID: id, question: question, transcript: transcript) }
    }
}
