import SwiftUI

enum DocumentationTopic: String, CaseIterable, Identifiable {
    case start = "Getting started", dictation = "Dictation", meetings = "Meetings"
    case models = "Local models", privacy = "Privacy & permissions", recovery = "Recovery"
    var id: Self { self }
    var introduction: String {
        switch self {
        case .start: "Record locally, review your words, and keep the original audio available."
        case .dictation: "Hold your shortcut to speak. Release it to transcribe, polish and paste."
        case .meetings: "Capture microphone and system audio without inviting a meeting bot."
        case .models: "Speech recognition and polishing are separate stages with separate models."
        case .privacy: "The native app processes recordings locally. Permissions are used only for their stated features."
        case .recovery: "A failed model request should not mean a lost recording."
        }
    }
    var sections: [(String, String)] {
        switch self {
        case .start: [
            ("Enable permissions", "Open Settings and check Microphone, Accessibility and Input Monitoring. System audio permission is required for meeting recording. Check again refreshes the permission status."),
            ("Native setup", "The first-run guide checks permissions, prepares a local model and explains the shortcut. A compatible existing model cache can skip preparation; an old ONNX model choice alone cannot. Set up later opens your library without marking setup complete. Review setup in Advanced reopens the guide."),
            ("One recording app", NativeShortcutStartup.isPreview ? "Quit the existing Lillo before enabling shortcuts in the native preview. This keeps two versions from responding to the same shortcut. Preview shortcuts are always enabled manually." : "After setup, enabled shortcuts resume when Lillo launches and permissions are available. Run only one recording version of Lillo at a time."),
            ("Your existing library", "Lillo reads your existing library without modifying its databases. New native recordings and edits are stored separately." + (NativeShortcutStartup.isPreview ? " This preview is not yet a production replacement." : "")),
            ("Startup", "Advanced → Start hidden keeps the main window closed when Lillo starts. Open it from the Dock or menu bar. Launch at login is available in the installed app; macOS may require approval in Login Items. The preview cannot register itself at login."),
            ("Appearance", "Choose System, Cream or Dark in Settings. Window and Lill background controls use 0–100 values. Lill appearance also includes width, listening and polishing height, background blur, glass fill and border highlight. The Listening, Polishing and Pasted preview uses the actual Lill view without starting a recording. Existing Lill settings are read in place; your changes are saved separately for the native app.")]
        case .dictation: [
            ("Choose a microphone", "In Settings, select Mac default or a specific input. The selection applies to the next dictation or meeting and does not change an active recording. Refresh inputs after connecting a device. If a chosen microphone is disconnected, recording reports an error instead of silently using another device."),
            ("Writing preferences", "Settings reads your existing vocabulary, snippets and app-specific styles until you explicitly Save writing preferences. Native changes are saved separately; the original settings and databases remain unchanged. Approximate matching uses a 0–100 control: zero allows exact matches only; higher values permit more variation. Use spoken=>replacement for an explicit spelling. Whole-dictation snippets and Verbatim style bypass polishing."),
            ("Speak at your own pace", "Pauses do not end a held recording. The optional ribbon shows provisional recognition. Streaming completes the transcript when you stop; saved audio is used for recovery if streaming fails."),
            ("Hands-free recording", "With Hold to talk enabled, double-tap the shortcut to keep recording without holding it. Press it again to finish. Turn Hold to talk off to use a single press to start and another press to stop."),
            ("Sound", "General → Sound lets you choose a microphone, feedback sound, output device and volume. Mute while recording temporarily mutes output during dictation and restores changes Lillo made when recording ends. Meeting capture does not mute system audio."),
            ("Polishing and paste", "Cleanup has a one-second budget for five words or fewer, two seconds for ten or fewer, and three seconds for longer text. Recognition and paste time are separate. If cleanup fails or exceeds its budget, the original recognized text is retained."),
            ("Skip or cancel", "Skip polishing preserves available text and continues to paste. The close button cancels the current operation. These are different actions."),
            ("No extra paste state", "Shortcut dictation attempts paste once after saving. There is no Ready or Click to paste state. If the editor does not accept the paste, use Copy last transcription."),
            ("Output preferences", "Advanced → Output can restore your previous clipboard or keep the dictation there, add a trailing space, and optionally press Enter, Control + Enter or Command + Enter after pasting. Leave automatic submission off if you want to review before sending. A pending submit is cancelled if another app is focused or a new dictation starts.")]
        case .meetings: [
            ("Call prompts", "When a supported call app or browser uses your mic, Lillo can ask to record. A prompt does not start recording. Get consent, then choose Start recording. Stop it yourself when the meeting ends."),
            ("Automatic summaries", "After transcription, Lillo uses Ollama on your Mac to draft a summary, decisions, action items and open questions. Open the meeting to read it. You can disable prompts or summaries in Meetings."),
            ("Start and stop", "Use Record meeting in the toolbar, the menu bar or your configured meeting shortcut. Stopping finalizes the original audio before transcription."),
            ("Saved as it progresses", "Transcript sections are saved as they finish. Pause transcription keeps audio and completed sections for Resume transcription."),
            ("Review meetings", "Edit titles and transcripts inline. Use the chevron to expand a meeting or the trash button to remove it."),
            ("Note templates", "Choose General, Standup, One-on-one, Interview, Sales or Follow-up email before generating. Email output is a draft only and is never sent. For original meetings, new generated notes stay separate until you choose Add to my notes."),
            ("Audio sources", "Microphone and System audio identify tracks, not individual speakers. When original timing evidence is missing, recovered tracks are labelled as potentially unaligned."),
            ("Naming a voice", "Expand Speaker timeline after analysis. Enter a verified name beside its track-qualified label and press Return. Names apply only to that analysis, not to transcript words. A new analysis requires names to be verified again; earlier name edits remain saved separately."),
            ("Speaker timeline", "After transcription finishes, Identify speakers optionally runs a separate local model. First use downloads its model files. The anonymous timeline preserves timing gaps and does not rewrite your transcript or identify people. Labels are separate per audio track: microphone S1 and system audio S1 are not necessarily the same person. Recording, transcription or model switching cancels this optional analysis; earlier saved evidence is retained if it fails or is cancelled.")]
        case .models: [
            ("Recognition", "Streaming dictation uses bundled Parakeet Unified English locally while you speak. Advanced → Transcription can disable streaming. Your selected recognition model remains available for meetings, other languages and recovery. First use of that model may download and prepare it."),
            ("Polishing", "Polishing can use local Qwen through Ollama or your configured cloud provider. If unavailable, dictation keeps the original recognized text."),
            ("Switching safely", "Finish recording and transcription before changing models. A failed model preparation retains the previous selection. Cold startup can be slower than an already loaded model."),
            ("Memory when idle", "Advanced → Release speech model controls when the recognition helper unloads. Active dictation and meeting transcription keep it loaded, including pauses and gaps between chunks. Shorter delays free memory sooner but can make the next cold recognition slower. Polishing uses a separate renewable fifteen-minute Ollama keep-alive.")]
        case .privacy: [
            ("Microphone", "Used to record speech. The app requests access when you explicitly start recording."),
            ("Accessibility and Input Monitoring", "Used for configured global shortcuts and insertion into your current editor. Paste does not activate or switch to another application."),
            ("System audio", "macOS groups system audio capture under screen-recording permission. The meeting recorder saves audio tracks, not screen video."),
            ("Network use", "Models may be downloaded during setup. Speech recognition runs locally. Choosing a cloud polishing provider sends recognized text to that provider; local polishing uses Ollama.")]
        case .recovery: [
            ("Find your recording", "Choose a meeting and use Show recordings. New native audio is stored under Library/Application Support/ca.theliminals.lillo.portfolio/native-meetings. Native dictation uses native-recordings beside it."),
            ("Interrupted meeting", "Saved audio can be recovered even when meeting metadata is incomplete. Resume transcription uses preserved audio and previously saved sections where available."),
            ("Paste did not arrive", "Use Copy last transcription from the menu bar. Lillo does not keep retrying or wait to paste into a later field."),
            ("Model did not respond", "Keep the saved audio. Retry after the model is available; do not delete the recording folder to reset a model.")]
        }
    }
}

struct NativeDocumentationView: View {
    @State private var selected: DocumentationTopic
    @State private var contentsExpanded = false
    private let secondaryText = NativePalette.text(.light).opacity(0.7)
    init(topic: DocumentationTopic = .start) { _selected = State(initialValue: topic) }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    NativeBrand().frame(width: 88, height: 34, alignment: .leading)
                    Text("Documentation").font(NativeTypography.caption).foregroundStyle(secondaryText)
                }.padding(.horizontal, 12)
                VStack(spacing: 4) {
                    ForEach(DocumentationTopic.allCases) { topic in
                        DocumentationNavigationButton(topic: topic, selected: selected == topic) { selected = topic }
                    }
                }
                Spacer()
                Text("ON YOUR MAC").font(NativeTypography.body(10, weight: .medium))
                    .tracking(1.4).foregroundStyle(secondaryText).padding(.horizontal, 12)
            }.padding(.horizontal, 16).padding(.vertical, 30).frame(width: 210)
            Rectangle().fill(LinearGradient(colors: [.clear, .black.opacity(0.12), .clear], startPoint: .top, endPoint: .bottom))
                .frame(width: 1).padding(.vertical, 18)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("GUIDES / \(selected.rawValue.uppercased())")
                                .font(NativeTypography.body(10, weight: .medium)).tracking(1.2).foregroundStyle(secondaryText)
                            Text(selected.rawValue).font(NativeTypography.heading(30)).fixedSize(horizontal: false, vertical: true)
                            Text(selected.introduction).font(NativeTypography.body(16)).foregroundStyle(secondaryText).lineSpacing(5)
                        }
                        NativeDivider()
                        DisclosureGroup(isExpanded: $contentsExpanded) {
                            VStack(alignment: .leading, spacing: 10) {
                            ForEach(selected.sections, id: \.0) { heading, _ in
                                Button(heading) { withAnimation(.easeInOut(duration: 0.24)) { scroll.scrollTo(heading, anchor: .top) } }
                                    .buttonStyle(NativePlainButtonStyle()).foregroundStyle(secondaryText)
                            }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
                        } label: {
                            Text("On this page").font(NativeTypography.body(12, weight: .medium)).foregroundStyle(secondaryText)
                        }
                        NativeDivider()
                        ForEach(selected.sections, id: \.0) { heading, description in
                            VStack(alignment: .leading, spacing: 12) {
                                Text(heading).font(NativeTypography.heading(20))
                                Text(description).lineSpacing(6).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }.id(heading)
                            NativeDivider()
                        }
                    }.frame(maxWidth: 640, alignment: .leading).padding(36).id("top")
                        .frame(maxWidth: .infinity, alignment: .center).background(NativeScrollChrome())
                }.scrollIndicators(.hidden)
                    .onChange(of: selected) { _, _ in contentsExpanded = false; scroll.scrollTo("top", anchor: .top) }
            }
        }.font(NativeTypography.body()).foregroundStyle(NativePalette.text(.light))
            .background(NativePalette.background(.light))
            .environment(\.colorScheme, .light).preferredColorScheme(.light)
            .frame(minWidth: 800, minHeight: 580)
    }
}

private struct DocumentationNavigationButton: View {
    let topic: DocumentationTopic
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Text(topic.rawValue).font(NativeTypography.body(13, weight: selected ? .medium : .regular))
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 10)
                .background(.black.opacity(selected ? 0.075 : hovered ? 0.035 : 0), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(NativePlainButtonStyle()).onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
