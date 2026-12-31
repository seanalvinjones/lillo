import SwiftUI
import LilloCore

/// A borderless, scrollbar-free transcript canvas. Edits live in Lillo's
/// native sidecar store so source databases and captured audio stay unchanged.
struct NativeMeetingTranscriptEditor: View {
    let meetingID: String
    let sourceText: String
    let directory: URL
    var title: String = ""
    var segments: [NativeMeetingSegment] = []
    var intervals: [MeetingSpeakerInterval] = []
    var names: [String: String] = [:]
    var me: String = ""
    @State private var editing = false
    @State private var draft = ""
    @State private var saved = ""
    @State private var loaded = false
    @State private var requested: String?
    @State private var saving: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !segments.isEmpty {
                let rows = SpeakerLabels.rows(segments: segments, intervals: intervals, names: names, me: me)
                let original = !loaded || draft == sourceText
                let output = original ? rows.map { $0.name.isEmpty ? $0.text : $0.name + "\n" + $0.text }.joined(separator: "\n\n") : SpeakerLabels.display(draft, me: me)
                HStack(spacing: 12) {
                    NativeTranscriptHeading(title: title, transcript: output)
                    Button(editing ? "Done" : "Edit") {
                        if editing { save() }
                        editing.toggle()
                    }.buttonStyle(NativeControlButtonStyle()).disabled(!loaded)
                }.padding(.vertical, 10)
                if !editing {
                    if original {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(rows) { row in
                                VStack(alignment: .leading, spacing: 6) {
                                    if !row.name.isEmpty {
                                        HStack(spacing: 10) {
                                            Text(row.name).font(NativeTypography.heading(16))
                                            Text(row.time).font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                                        }
                                    }
                                    Text(verbatim: row.text).font(NativeTypography.body()).lineSpacing(5).textSelection(.enabled)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(verbatim: output).font(NativeTypography.body()).lineSpacing(5).textSelection(.enabled)
                    }
                }
            }
            if loaded && (segments.isEmpty || editing) {
                NativeCanvasEditor(text: $draft, fontSize: 14) { active in
                    if !active { save() }
                }
                .frame(minHeight: 220, idealHeight: 340, maxHeight: 460)
                .accessibilityLabel("Meeting transcript")
            }
            if let error { NativeNotice(error) }
        }
        .task(id: meetingID) { await load() }
        .onChange(of: sourceText) { old, new in
            if !editing && draft == old && saved == old {
                draft = new
                saved = new
            }
        }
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
        // Saves run one after another, so an older draft can never land last.
        guard loaded, draft != (requested ?? saved) else { return }
        let value = draft, previous = saving
        requested = value
        saving = Task {
            await previous?.value
            do {
                _ = try await LibraryEdits(root: directory.appendingPathComponent("native-library-edits"))
                    .update(meetingID: meetingID, transcript: value)
                saved = value
                if requested == value { requested = nil }
                error = nil
            } catch { if requested == value { requested = nil }; self.error = "The transcript edit could not be saved. \(error.localizedDescription)" }
        }
    }
}

enum SpeakerLabels {
    struct Row: Identifiable {
        let id: UUID
        let name: String
        let text: String
        let time: String
    }
    static func owner(_ me: String) -> String {
        let clean = me.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "Me" : clean
    }
    static func description(_ key: String) -> String {
        let suffix = key.split(separator: ":").last.map(String.init) ?? key
        return (key.hasPrefix("microphone:") ? "Mic " : "Speaker ") + (suffix.hasPrefix("S") ? String(suffix.dropFirst()) : suffix)
    }
    static func label(key: String, names: [String: String], me: String) -> String {
        if let name = names[key], !name.isEmpty { return name }
        return key.hasPrefix("microphone:") ? owner(me) : description(key)
    }
    static func display(_ text: String, me: String) -> String {
        text.components(separatedBy: "\n\n").map { paragraph in
            if paragraph.hasPrefix("Microphone\n") { return owner(me) + String(paragraph.dropFirst(10)) }
            if paragraph.hasPrefix("System audio\n") { return "Other participants" + String(paragraph.dropFirst(12)) }
            return paragraph
        }.joined(separator: "\n\n")
    }
    static func rows(segments: [NativeMeetingSegment], intervals: [MeetingSpeakerInterval],
                     names: [String: String], me: String) -> [Row] {
        let sorted = intervals.sorted { $0.start < $1.start }
        var active: [MeetingSpeakerInterval] = []
        var index = 0
        return segments.sorted { $0.start < $1.start }.map { segment in
            while index < sorted.count && sorted[index].start < segment.end {
                active.append(sorted[index])
                index += 1
            }
            active.removeAll { $0.end <= segment.start }
            var labels: [String] = []
            for item in active where item.track == segment.source && item.start < segment.end {
                let name = label(key: item.speakerKey, names: names, me: me)
                if !labels.contains(name) { labels.append(name) }
            }
            let fallback = segment.source == "microphone" ? owner(me) : "Other participants"
            let name = segment.source == "imported" ? "" : (labels.isEmpty ? fallback : labels.joined(separator: " · "))
            let seconds = Int(max(0, min(segment.start, 99999999)))
            return Row(id: segment.id, name: name, text: segment.text,
                       time: String(format: "%d:%02d", seconds / 60, seconds % 60))
        }
    }
}
