import SwiftUI
import LilloCore

struct OriginalMeetingRow: View {
    let record: MeetingRecord
    @ObservedObject var model: LibraryModel
    @State private var title = ""
    @FocusState private var editing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            TextField("Meeting title", text: $title).textFieldStyle(.plain).focused($editing)
                .lilloTrailingTextFade()
                .onSubmit { save() }
                .accessibilityHint("Edit the meeting title inline")
            Text("\(record.segmentCount) transcript segments").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
        }.padding(.vertical, 5).contentShape(Rectangle())
            .onAppear { title = model.title(record) }
            .onChange(of: model.title(record)) { _, value in if !editing { title = value } }
            .onChange(of: editing) { _, focused in if !focused { save() } }
            .onDisappear { if editing { save() } }
    }
    private func save() {
        guard title != model.title(record) else { return }
        let value = title
        Task { await model.edit(record.id, title: value) }
    }
}

struct OriginalMeetingDetail: View {
    let record: MeetingRecord
    @ObservedObject var model: LibraryModel
    var onDeleted: () -> Void = {}
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            OriginalMeetingDetailHeader(record: record, model: model, onDeleted: onDeleted)
            if let folder = record.folder {
                Button("Show recordings", systemImage: "folder") { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) }.buttonStyle(NativeBorderlessButtonStyle())
            }
            Text("Edits are saved in the native workspace. Original meeting files remain unchanged.").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
            NativeDivider()
            if model.loadingTranscript || model.loadedMeetingID != record.id {
                ProgressView("Loading meeting")
            } else {
                NativeTranscriptHeading(title: model.title(record), transcript: model.transcript)
                if model.transcript.isEmpty {
                    Text("No transcript has been saved yet.")
                } else {
                    NativeMeetingTranscriptEditor(meetingID: record.id, sourceText: model.transcript, directory: model.directory)
                }
            }
        }
    }
}

struct OriginalMeetingDetailHeader: View {
    let record: MeetingRecord
    @ObservedObject var model: LibraryModel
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
            .disabled(deleting)
        }
        .onAppear { title = model.title(record) }
        .onChange(of: model.title(record)) { _, value in if !editing { title = value } }
        .onChange(of: editing) { _, focused in if !focused { save() } }
        .onDisappear { save() }
        .confirmationDialog("Remove this meeting from Lillo?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Remove Meeting", role: .destructive) {
                deleting = true
                Task {
                    if await model.delete(record) { onDeleted() }
                    deleting = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The original recording files stay unchanged; this removes the meeting from Lillo.")
        }
    }
    private func save() {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != model.title(record) else { return }
        Task { await model.edit(record.id, title: clean) }
    }
}
