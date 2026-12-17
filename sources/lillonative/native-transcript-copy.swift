import SwiftUI
import AppKit

struct NativeTranscriptCopyButton: View {
    let text: String
    var iconOnly = false
    @State private var copied = false
    var body: some View {
        Button {
            let board = NSPasteboard.general
            board.clearContents()
            copied = board.setString(text, forType: .string)
        } label: {
            if iconOnly { Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 24, height: 24) }
            else { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") }
        }.accessibilityLabel(copied ? "Copied" : "Copy transcript").help(copied ? "Copied" : "Copy transcript")
            .font(NativeTypography.body(12)).buttonStyle(NativeBorderlessButtonStyle())
            .disabled(text.isEmpty)
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { copied = false }
            }
    }
}

struct NativeTranscriptHeading: View {
    let title: String
    let transcript: String
    @State private var expanded = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack {
            Text("Transcript").font(NativeTypography.body(14, weight: .medium))
            Spacer()
            NativeTranscriptCopyButton(text: transcript, iconOnly: true)
            Button { expanded = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(NativeBorderlessButtonStyle()).accessibilityLabel("Expand transcript").help("Expand transcript")
                .disabled(transcript.isEmpty)
        }
        .sheet(isPresented: $expanded) {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(title).font(NativeTypography.heading(20)).lineLimit(2)
                    Spacer()
                    NativeTranscriptCopyButton(text: transcript, iconOnly: true)
                    Button { expanded = false } label: { Image(systemName: "xmark") }
                        .buttonStyle(NativeBorderlessButtonStyle()).accessibilityLabel("Close transcript").keyboardShortcut(.cancelAction)
                }
                NativeDivider()
                ScrollView {
                    Text(transcript).font(NativeTypography.body(14)).textSelection(.enabled).lineSpacing(6)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 16)
                }.scrollIndicators(.hidden)
            }.padding(28).frame(minWidth: 560, idealWidth: 680, minHeight: 420, idealHeight: 560)
                .foregroundStyle(NativePalette.text(scheme))
                .background(scheme == .dark ? Color(red: 16/255, green: 16/255, blue: 16/255) : Color(red: 1, green: 247/255, blue: 242/255))
        }
    }
}
