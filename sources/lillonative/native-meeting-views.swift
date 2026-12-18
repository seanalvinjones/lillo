import SwiftUI
import LilloCore

struct NativeMeetingDisclosure: View {
    let expanded: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 11, weight: .medium)).frame(width: 24, height: 24)
        }
        .buttonStyle(NativePlainButtonStyle())
        .help(expanded ? "Collapse meeting" : "Expand meeting")
        .accessibilityLabel(expanded ? "Collapse meeting" : "Expand meeting")
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }
}

struct NativeMeetingDeleteControl: View {
    let prompt: String
    let message: String
    var disabled = false
    let action: () async -> Bool
    @State private var confirming = false
    @State private var deleting = false
    var body: some View {
        Button { confirming = true } label: {
            Image(systemName: deleting ? "ellipsis" : "trash").frame(width: 24, height: 24)
        }
        .buttonStyle(NativePlainButtonStyle())
        .help("Delete meeting")
        .accessibilityLabel("Delete meeting")
        .disabled(disabled || deleting)
        .confirmationDialog(prompt, isPresented: $confirming, titleVisibility: .visible) {
            Button("Delete Meeting", role: .destructive) {
                deleting = true
                Task { _ = await action(); deleting = false }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text(message) }
    }
}

struct NativeMeetingRow: View {
    let record: NativeMeeting
    @ObservedObject var meetings: NativeMeetingModel = .shared
    @State private var title = ""
    @FocusState private var editing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Meeting title", text: $title).textFieldStyle(.plain).focused($editing)
                .lilloTrailingTextFade()
                .onSubmit { Task { await meetings.edit(record, title: title) } }
                .accessibilityHint("Edit the meeting title inline")
            Text(status).font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
        }.padding(.vertical, 5).contentShape(Rectangle())
            .onAppear { title = record.title }
            .onChange(of: record.title) { _, value in if !editing { title = value } }
            .onChange(of: editing) { _, value in
                if !value, title != record.title { Task { await meetings.edit(record, title: title) } }
            }
    }
    private var status: String {
        if meetings.startingID == record.id { return "Starting recording" }
        if meetings.activeID == record.id { return "Recording" }
        if meetings.generatingNotesID == record.id { return "Writing summary…" }
        if meetings.notesQueue.contains(record.id) { return "Summary queued" }
        if meetings.processingID == record.id { return "Transcribing · \(record.segments.count) sections saved" }
        if meetings.pendingIDs.contains(record.id) { return "Queued · recording saved" }
        if record.status == .recording || record.status == .transcribing { return "Interrupted · recording saved" }
        return record.status == .complete ? record.created.formatted(date: .abbreviated, time: .shortened) : "Audio saved · resume transcription"
    }
}

struct NativeMeetingDetail: View {
    let record: NativeMeeting
    @ObservedObject var meetings: NativeMeetingModel = .shared
    var onDeleted: () -> Void = {}
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            NativeMeetingDetailHeader(record: record, meetings: meetings, onDeleted: onDeleted)
            if !record.segments.contains(where: { $0.source == "imported" }) {
            HStack {
                Button("Show recordings", systemImage: "folder") { NSWorkspace.shared.open(record.directory) }
                if meetings.processingID == record.id {
                    Button("Pause transcription") { meetings.pauseTranscription() }
                } else if record.status != .complete, meetings.activeID != record.id {
                    Button("Resume transcription", systemImage: "arrow.clockwise") { meetings.transcribe(record) }
                }
            }.buttonStyle(NativeBorderlessButtonStyle())
            }
            if let error = record.error { Text(error).font(NativeTypography.body(13)).foregroundStyle(.lilloSecondary) }
            if record.status == .complete && !record.segments.isEmpty {
                MeetingSummary(record: record, meetings: meetings)
            }
            NativeTranscriptHeading(title: record.title, transcript: record.transcript)
            if !record.segments.contains(where: { $0.source == "imported" }) {
            HStack {
                if meetings.speakerAnalysisID == record.id {
                    ProgressView().controlSize(.small)
                    Text("Identifying speakers")
                    Button("Cancel") { meetings.cancelSpeakerAnalysis() }.buttonStyle(NativeBorderlessButtonStyle())
                } else {
                    Button("Identify speakers", systemImage: "person.2") { meetings.identifySpeakers(record) }
                        .buttonStyle(NativeBorderlessButtonStyle())
                        .disabled(record.status != .complete || meetings.speakerAnalysisID != nil)
                }
            }
            Text("Optional local analysis. Downloads a speaker model on first use; leaves your transcript unchanged.")
                .font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
            if let error = meetings.speakerError { Text(error).font(NativeTypography.caption).foregroundStyle(.lilloSecondary) }
            if let error = meetings.speakerReadError { Text(error).font(NativeTypography.caption).foregroundStyle(.lilloSecondary) }
            if let evidence = meetings.speakerEvidence[record.id] {
                DisclosureGroup("Speaker timeline") {
                    Text("Labels are separate per track. Add a name only when you know the voice; press Return to save. Names do not change the transcript.")
                        .font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(Set(evidence.intervals.map(\.speakerKey))).sorted(), id: \.self) { key in
                                NativeSpeakerNameRow(speakerKey: key, savedName: meetings.speakerNames[record.id]?[key]) { name in
                                    await meetings.renameSpeaker(id: record.id, speaker: meetings.speakerNames[record.id]?[key] ?? key, name: name)
                                }.id("\(key):\(evidence.created.timeIntervalSinceReferenceDate)")
                                    .disabled(meetings.speakerAnalysisID != nil)
                            }
                        }
                    }.scrollIndicators(.hidden).background(NativeScrollChrome()).frame(maxHeight: 160)
                    if evidence.timingIsEstimated { Text("Timing is approximate for this recovered recording.").font(NativeTypography.caption).foregroundStyle(.lilloSecondary) }
                    if evidence.intervals.isEmpty { Text("No speaker intervals were detected.").font(NativeTypography.caption) }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(evidence.intervals) { interval in
                                HStack {
                                    Text("\(interval.start, specifier: "%.1f")–\(interval.end, specifier: "%.1f") s").monospacedDigit()
                                    Text("\(interval.track == "microphone" ? "Microphone" : "System audio") · \(meetings.speakerNames[record.id]?[interval.speakerKey] ?? interval.speaker)")
                                }.font(NativeTypography.caption)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.scrollIndicators(.hidden).background(NativeScrollChrome()).frame(maxHeight: 200)
                }
            }
            }
            if record.segments.isEmpty {
                Text("Your recording is saved. Transcript sections appear here as they finish.").foregroundStyle(.lilloSecondary)
            } else {
                NativeMeetingTranscriptEditor(meetingID: "native:" + record.id.uuidString,
                    sourceText: record.transcript, directory: meetings.dataDirectory)
            }
        }
        .task(id: record.id) { await meetings.loadSpeakerEvidence(id: record.id) }
    }
}

struct NativeMeetingDetailHeader: View {
    let record: NativeMeeting
    @ObservedObject var meetings: NativeMeetingModel
    let onDeleted: () -> Void
    @State private var title = ""
    @State private var confirmingDelete = false
    @State private var deleting = false
    @FocusState private var editing: Bool
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            TextField("Meeting title", text: $title)
                .textFieldStyle(.plain)
                .font(NativeTypography.heading(24))
                .lilloTrailingTextFade()
                .focused($editing)
                .onSubmit { save() }
                .accessibilityHint("Edit the meeting title inline")
            Spacer(minLength: 16)
            Button(role: .destructive) { confirmingDelete = true } label: {
                Label(deleting ? "Deleting…" : "Delete", systemImage: "trash")
            }
            .buttonStyle(NativeBorderlessButtonStyle())
            .disabled(deleting || meetings.activeID == record.id || meetings.processingID == record.id)
        }
        .onAppear { title = record.title }
        .onChange(of: record.title) { _, value in if !editing { title = value } }
        .onChange(of: editing) { _, focused in if !focused { save() } }
        .onDisappear { save() }
        .confirmationDialog("Move this meeting to Trash?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Move Meeting to Trash", role: .destructive) {
                deleting = true
                Task {
                    if await meetings.delete(record) { onDeleted() }
                    deleting = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The transcript and recording folder will move to the macOS Trash.")
        }
    }
    private func save() {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != record.title else { return }
        Task { await meetings.edit(record, title: clean) }
    }
}

struct NativeSpeakerNameRow: View {
    let speakerKey: String
    let savedName: String?
    let save: (String) async -> Void
    @State private var draft = ""
    @State private var saving = false
    @FocusState private var focused: Bool
    init(speakerKey: String, savedName: String?, save: @escaping (String) async -> Void) {
        self.speakerKey = speakerKey; self.savedName = savedName; self.save = save
        _draft = State(initialValue: savedName ?? "")
    }
    var body: some View {
        HStack(spacing: 16) {
            Text(speakerKey).font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
            TextField("Add name", text: $draft).textFieldStyle(.plain)
                .accessibilityLabel("Name for \(speakerKey)")
                .focused($focused).disabled(saving)
                .padding(.vertical, 5)
                .overlay(alignment: .bottom) { Rectangle().fill(.primary.opacity(0.12)).frame(height: 1) }
                .onSubmit {
                    guard !saving, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    saving = true
                    Task { await save(draft); saving = false }
                }
        }
        .onAppear { draft = savedName ?? "" }
        .onChange(of: savedName) { _, value in if !focused { draft = value ?? "" } }
    }
}

private struct MeetingSummary: View {
    let record: NativeMeeting
    @ObservedObject var meetings: NativeMeetingModel
    @State private var draft = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Meeting summary").font(NativeTypography.body(14, weight: .semibold))
                Spacer()
                if meetings.generatingNotesID == record.id {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { meetings.cancelNotes() }
                } else if meetings.notesQueue.contains(record.id) {
                    Text("Queued")
                } else if draft.isEmpty {
                    Button("Generate summary") { meetings.generateNotes(record) }
                        .disabled(meetings.generatingNotesID != nil)
                }
            }.buttonStyle(NativeBorderlessButtonStyle())
            if !draft.isEmpty {
                Text(draft).font(NativeTypography.body(13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if !record.notes.isEmpty {
                Text("My notes").font(NativeTypography.body(14, weight: .semibold))
                Text(record.notes).textSelection(.enabled)
            }
        }.task(id: meetings.draftVersion) {
            do { draft = try await meetings.generatedDraft(for: record.id) }
            catch { if !Task.isCancelled { meetings.error = error.localizedDescription } }
        }
    }
}
