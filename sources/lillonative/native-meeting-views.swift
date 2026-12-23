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
        HStack(spacing: 12) {
            TextField("Meeting title", text: $title).textFieldStyle(.plain).focused($editing)
                .lilloTrailingTextFade()
                .onSubmit { Task { await meetings.edit(record, title: title) } }
                .accessibilityHint("Edit the meeting title inline")
            HStack(spacing: 6) {
                if meetings.activeID == record.id { Circle().fill(.red).frame(width: 7, height: 7) }
                else if meetings.startingID == record.id || meetings.generatingNotesID == record.id || meetings.processingID == record.id {
                    ProgressView().controlSize(.mini)
                }
                Text(status).font(NativeTypography.caption).foregroundStyle(.lilloSecondary).lineLimit(1).fixedSize()
            }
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
        if meetings.processingID == record.id { return "Transcribing…" }
        if meetings.pendingIDs.contains(record.id) { return "Queued" }
        if record.status == .recording || record.status == .transcribing { return "Interrupted · recording saved" }
        return record.status == .complete ? record.created.formatted(date: .abbreviated, time: .shortened) : "Ready to transcribe"
    }
}

struct NativeMeetingDetail: View {
    let record: NativeMeeting
    @ObservedObject var meetings: NativeMeetingModel = .shared
    var inline = false
    var onDeleted: () -> Void = {}
    @State var transcriptSelected = false
    @AppStorage("meetingDisplayName") private var meetingName = ""
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !inline { NativeMeetingDetailHeader(record: record, meetings: meetings, onDeleted: onDeleted) }
            if record.status == .complete && !record.segments.isEmpty {
                HStack {
                    HStack(spacing: 20) {
                        ForEach([false,true], id: \.self) { transcript in
                            Button {
                                withAnimation(.easeOut(duration: 0.16)) { transcriptSelected = transcript }
                            } label: {
                                Text(transcript ? "Transcript" : "Summary").font(NativeTypography.body())
                                    .foregroundStyle(transcriptSelected == transcript ? NativePalette.text(scheme) : NativePalette.secondary(scheme))
                                    .padding(.vertical, 9)
                                    .overlay(alignment: .bottom) {
                                        if transcriptSelected == transcript { Capsule().fill(NativePalette.text(scheme)).frame(height: 2) }
                                    }
                            }.buttonStyle(NativePlainButtonStyle())
                                .accessibilityAddTraits(transcriptSelected == transcript ? .isSelected : [])
                        }
                    }
                    Spacer()
                    if !record.segments.contains(where: { $0.source == "imported" }) {
                        Button { NSWorkspace.shared.open(record.directory) } label: { Image(systemName: "folder") }
                            .buttonStyle(NativePlainButtonStyle()).help("Show recordings").accessibilityLabel("Show recordings")
                    }
                }
                if transcriptSelected { transcript }
                else { MeetingSummary(record: record, meetings: meetings) }
            } else if meetings.activeID != record.id && meetings.startingID != record.id {
                if let error = record.error { Text(error).font(NativeTypography.detail).foregroundStyle(.lilloSecondary) }
                if meetings.processingID == record.id {
                    Button("Pause transcription") { meetings.pauseTranscription() }
                } else if !meetings.pendingIDs.contains(record.id) {
                    Button("Resume transcription", systemImage: "arrow.clockwise") { meetings.transcribe(record) }
                }
                if !record.segments.isEmpty { transcript }
                Button("Show recordings", systemImage: "folder") { NSWorkspace.shared.open(record.directory) }
                    .buttonStyle(NativeBorderlessButtonStyle())
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 16)
    }
    private var transcript: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !record.segments.contains(where: { $0.source == "imported" }) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        if meetings.speakerAnalysisID == record.id {
                            ProgressView().controlSize(.small)
                            Text("Identifying speakers")
                            Button("Cancel") { meetings.cancelSpeakerAnalysis() }.buttonStyle(NativeBorderlessButtonStyle())
                        } else {
                            Button(meetings.speakerEvidence[record.id] == nil ? "Identify speakers" : "Identify speakers again", systemImage: "person.2.wave.2") { meetings.identifySpeakers(record) }
                                .buttonStyle(NativeControlButtonStyle())
                                .disabled(record.status != .complete || meetings.speakerAnalysisID != nil)
                        }
                    }
                    Text("Groups voices by when they spoke. You can add names afterward. The first run downloads a model to this Mac.")
                        .font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                    if let error = meetings.speakerError { Text(error).font(NativeTypography.caption).foregroundStyle(.lilloSecondary) }
                    if let error = meetings.speakerReadError { Text(error).font(NativeTypography.caption).foregroundStyle(.lilloSecondary) }
                    if let evidence = meetings.speakerEvidence[record.id] {
                        DisclosureGroup("Names and speaker timeline") {
                            Text("Press Return to save a name.")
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
                                            Text(SpeakerLabels.label(key: interval.speakerKey, names: meetings.speakerNames[record.id] ?? [:], me: meetingName))
                                        }.font(NativeTypography.caption)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.scrollIndicators(.hidden).background(NativeScrollChrome()).frame(maxHeight: 200)
                        }
                    }
                }
            }
            if record.segments.isEmpty {
                Text("Your recording is saved. Transcript sections appear here as they finish.").foregroundStyle(.lilloSecondary)
            } else {
                NativeMeetingTranscriptEditor(meetingID: "native:" + record.id.uuidString,
                    sourceText: record.transcript, directory: meetings.dataDirectory,
                    title: record.title, segments: record.segments,
                    intervals: meetings.speakerEvidence[record.id]?.intervals ?? [],
                    names: meetings.speakerNames[record.id] ?? [:], me: meetingName)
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
                .font(NativeTypography.section)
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
            Text(SpeakerLabels.description(speakerKey)).font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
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

struct SummaryLine: Equatable {
    let text: String
    let level: Int
    var heading: Bool { level > 0 }
    var size: CGFloat { level == 1 ? 27 : level == 2 ? 22 : 18 }
    let bullet: Bool
    static func parse(_ input: String) -> [SummaryLine] {
        input.split(whereSeparator: \.isNewline).compactMap { source in
            var line = String(source).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("```"), !["---","***","___"].contains(line) else { return nil }
            let depth = line.prefix(while: { $0 == "#" }).count
            let subtitle = line.hasPrefix("**") && line.hasSuffix("**")
            line = line.replacingOccurrences(of: #"^#{1,6}\s*|^>\s*"#, with: "", options: .regularExpression)
            let before = line
            line = line.replacingOccurrences(of: #"^(?:[-*+•]|\d+[.)])\s+|^\[[ xX]\]\s*"#, with: "", options: .regularExpression)
            let bullet = line != before
            line = line.replacingOccurrences(of: #"^\[[ xX]\]\s*"#, with: "", options: .regularExpression)
            if let inline = try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                line = String(inline.characters)
            }
            let label = line.trimmingCharacters(in: CharacterSet(charactersIn: ": ")).lowercased()
            if label == "summary" || label == "meeting summary" { return nil }
            let section = ["decisions","next steps","action items","open questions","key points","progress","blockers","commitments","discussion","feedback","check-in","follow-up","customer needs","objections","candidate background","evidence","concerns"].contains(label)
            let level = depth > 0 ? min(depth, 3) : section ? 2 : subtitle ? 3 : 0
            return line.isEmpty ? nil : SummaryLine(text: line, level: level, bullet: bullet)
        }
    }
}

private struct MeetingSummary: View {
    let record: NativeMeeting
    @ObservedObject var meetings: NativeMeetingModel
    @State private var lines: [SummaryLine] = []
    @State private var loading = true
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if meetings.generatingNotesID == record.id {
                HStack { ProgressView().controlSize(.small); Text("Writing summary…"); Spacer()
                    Button("Cancel") { meetings.cancelNotes() }.buttonStyle(NativeBorderlessButtonStyle()) }
            } else if meetings.notesQueue.contains(record.id) {
                Label("Summary queued", systemImage: "clock").foregroundStyle(.lilloSecondary)
            } else if loading { ProgressView().controlSize(.small) }
            else if lines.isEmpty {
                Button("Generate summary", systemImage: "sparkles") { meetings.generateNotes(record) }.buttonStyle(NativeControlButtonStyle()).disabled(meetings.generatingNotesID != nil)
            }
            ForEach(lines.indices, id: \.self) { index in
                let line = lines[index]
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if line.bullet { Text("•").foregroundStyle(.lilloSecondary) }
                    Text(verbatim: line.text).font(line.heading ? NativeTypography.heading(line.size) : NativeTypography.body())
                        .lineSpacing(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .accessibilityAddTraits(line.heading ? .isHeader : [])
                }.padding(.top, line.heading && index > 0 ? 14 : 0)
            }
            if !record.notes.isEmpty {
                DisclosureGroup("My notes") { Text(verbatim: record.notes).textSelection(.enabled) }
            }
        }.task(id: meetings.draftVersion) {
            defer { loading = false }
            do { lines = SummaryLine.parse(try await meetings.generatedDraft(for: record.id)) }
            catch { if !Task.isCancelled { meetings.error = error.localizedDescription } }
        }
    }
}
