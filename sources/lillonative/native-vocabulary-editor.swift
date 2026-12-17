import SwiftUI
import LilloCore

struct NativeVocabularyRule: Equatable {
    struct ValidationError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    let spoken: String
    let written: String
    init(_ value: String) {
        if let separator = value.range(of: "=>") {
            spoken = String(value[..<separator.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            written = String(value[separator.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else { spoken = value; written = value }
    }
    static func adding(spoken: String, written: String, to existing: [String]) throws -> [String] {
        let spoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let written = written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty, !written.isEmpty, spoken.count <= 80, written.count <= 80,
              !spoken.contains("=>"), !written.contains("=>"), !spoken.contains(where: \.isNewline), !written.contains(where: \.isNewline) else {
            throw ValidationError("Enter a spoken and written form, up to 80 characters each.")
        }
        guard !existing.contains(where: { NativeVocabularyRule($0).written.caseInsensitiveCompare(written) == .orderedSame }) else {
            throw ValidationError("That written form is already in your vocabulary.")
        }
        return existing + [spoken + "=>" + written]
    }
}

struct NativeVocabularyEditor: View {
    @ObservedObject var model: NativeWritingSettingsModel
    @ObservedObject private var capture = NativeVocabularyCapture.shared
    @State private var spoken = ""
    @State private var written = ""
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Custom Words").font(NativeTypography.body(14, weight: .medium))
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("What Lillo hears").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                    HStack(spacing: 6) {
                        TextField("Spoken form", text: $spoken).textFieldStyle(.plain).accessibilityLabel("Spoken form").disabled(capture.isBusy)
                        Button {
                            if capture.phase == .listening { capture.stop() }
                            else { Task { await capture.start() } }
                        } label: {
                            if capture.phase == .starting || capture.phase == .transcribing || capture.phase == .cancelling { ProgressView().controlSize(.mini) }
                            else { Image(systemName: capture.phase == .listening ? "stop.fill" : "mic").frame(width: 24, height: 24) }
                        }.buttonStyle(NativeBorderlessButtonStyle()).accessibilityLabel(capture.phase == .listening ? "Stop pronunciation recording" : "Record pronunciation")
                            .disabled(capture.isBusy && capture.phase != .listening)
                    }
                    NativeDivider()
                }.frame(maxWidth: .infinity)
                Image(systemName: "arrow.right").foregroundStyle(.lilloSecondary).padding(.bottom, 7)
                VStack(alignment: .leading, spacing: 6) {
                    Text("What to write").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                    TextField("Correct spelling", text: $written).textFieldStyle(.plain).accessibilityLabel("Written form").frame(height: 24).onSubmit { add() }
                    NativeDivider()
                }.frame(maxWidth: .infinity)
                Button("Add") { add() }.disabled(capture.isBusy || spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let captureError = capture.error { Text(captureError).font(NativeTypography.caption).foregroundStyle(.orange) }
            if let error { Text(error).font(NativeTypography.caption).foregroundStyle(.orange) }
            ForEach(Array(model.preferences.customWords.enumerated()), id: \.offset) { _, value in
                let rule = NativeVocabularyRule(value)
                HStack(spacing: 10) {
                    Text(rule.spoken).foregroundStyle(.lilloSecondary).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.right").foregroundStyle(.lilloSecondary)
                    Text(rule.written).frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        var preferences = model.preferences
                        preferences.customWords.removeAll { $0 == value }
                        Task { await model.save(preferences) }
                    } label: { Image(systemName: "xmark").frame(width: 22, height: 22) }
                        .buttonStyle(NativeBorderlessButtonStyle()).accessibilityLabel("Remove " + rule.written)
                }.font(NativeTypography.body(13))
            }
        }.disabled(model.saving)
            .onChange(of: capture.result) { _, value in if let value { spoken = value } }
            .onDisappear { capture.cancel() }
    }
    private func add() {
        guard !capture.isBusy, !model.saving else { return }
        do {
            let capturedSpoken = spoken
            let capturedWritten = written
            var preferences = model.preferences
            preferences.customWords = try NativeVocabularyRule.adding(spoken: capturedSpoken, written: capturedWritten, to: preferences.customWords)
            error = nil
            Task {
                await model.save(preferences)
                guard model.error == nil else { return }
                do {
                    try capture.claim(spoken: capturedSpoken, written: capturedWritten)
                    spoken = ""; written = ""
                } catch {
                    self.error = "The word was saved, but its pronunciation sample could not be linked. \(error.localizedDescription)"
                }
            }
        } catch { self.error = error.localizedDescription }
    }
}
