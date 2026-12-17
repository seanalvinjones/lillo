import SwiftUI
import LilloCore

/// A borderless, scrollbar-free transcript canvas. Edits live in Lillo's
/// native sidecar store so source databases and captured audio stay unchanged.
struct NativeMeetingTranscriptEditor: View {
    let meetingID: String
    let sourceText: String
    let directory: URL
    @State private var draft = ""
    @State private var saved = ""
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NativeCanvasEditor(text: $draft, fontSize: 14) { editing in
                if !editing { save() }
            }
            .frame(minHeight: 220, idealHeight: 340, maxHeight: 460)
            .accessibilityLabel("Meeting transcript")
            if let error { Text(error).font(NativeTypography.caption).foregroundStyle(.orange) }
        }
        .task(id: meetingID) { await load() }
        .onDisappear { save() }
    }

    private func load() async {
        do {
            let edit = try await LibraryEdits(root: directory.appendingPathComponent("native-library-edits")).read(meetingID: meetingID)
            let value = edit.transcript ?? sourceText
            draft = value
            saved = value
            loaded = true
            error = nil
        } catch { self.error = "The transcript edit could not be loaded. \(error.localizedDescription)" }
    }

    private func save() {
        guard loaded, draft != saved else { return }
        let value = draft
        Task {
            do {
                _ = try await LibraryEdits(root: directory.appendingPathComponent("native-library-edits"))
                    .update(meetingID: meetingID, transcript: value)
                saved = value
                error = nil
            } catch { self.error = "The transcript edit could not be saved. \(error.localizedDescription)" }
        }
    }
}
