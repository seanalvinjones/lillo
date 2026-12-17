import SwiftUI
import LilloCore

struct NativePromptSettings: View {
    @ObservedObject var model: NativeWritingSettingsModel
    @State private var creating = false
    @State private var name = ""
    @State private var instructions = ""
    private var selected: PolishingPrompt? { model.preferences.selectedPolishingPrompt }
    private var valid: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var dirty: Bool { name != selected?.name || instructions != selected?.prompt }
    var body: some View {
        NativeSettingsGroup(title: "Prompts") {
            VStack(alignment: .leading, spacing: 16) {
                Text("Selected prompt").font(NativeTypography.body(14, weight: .medium))
                HStack {
                    NativeChoice(title: "Selected prompt", selection: Binding(get: { selected?.id ?? "" }, set: { id in
                        var value = model.preferences
                        value.selectedPolishingPromptID = id
                        Task { await model.save(value); resetDraft() }
                    }), options: model.preferences.availablePrompts.map { ($0.id, $0.name) })
                        .disabled(creating || model.saving || model.preferences.availablePrompts.isEmpty)
                    Spacer(minLength: 0)
                    Button("Create new") { creating = true; name = ""; instructions = "" }.disabled(creating || model.saving)
                }
                if creating || selected != nil {
                    Text("Prompt name").font(NativeTypography.body(13, weight: .medium))
                    TextField("Name your prompt", text: $name).textFieldStyle(.plain)
                        .accessibilityLabel("Prompt name")
                    NativeDivider()
                    Text("Instructions").font(NativeTypography.body(13, weight: .medium))
                    NativeCanvasEditor(text: $instructions).frame(height: 140).accessibilityLabel("Prompt instructions")
                    NativeDivider()
                    Text("Dictation is supplied with these instructions. Return only the text you want pasted.")
                        .font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                    HStack {
                        Button(creating ? "Create prompt" : "Update prompt") { saveDraft() }
                            .disabled(!valid || model.saving || (!creating && !dirty))
                        if creating {
                            Button("Cancel") { creating = false; resetDraft() }
                        } else {
                            Button("Delete prompt") {
                                guard let selected else { return }
                                var value = model.preferences
                                value.polishingPrompts = value.availablePrompts.filter { $0.id != selected.id }
                                value.selectedPolishingPromptID = value.polishingPrompts?.first?.id
                                Task { await model.save(value); resetDraft() }
                            }.disabled(model.saving)
                        }
                    }
                } else {
                    Text("Create a prompt to customize polishing. Until then, Lillo uses its standard cleanup instructions.")
                        .font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                }
            }.padding(16)
        }.onAppear { resetDraft() }
            .onChange(of: model.loaded) { _, _ in resetDraft() }
    }
    private func resetDraft() {
        name = selected?.name ?? ""
        instructions = selected?.prompt ?? ""
    }
    private func saveDraft() {
        var value = model.preferences
        let prompt = PolishingPrompt(id: creating ? UUID().uuidString : (selected?.id ?? UUID().uuidString),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            prompt: instructions.trimmingCharacters(in: .whitespacesAndNewlines))
        var prompts = value.availablePrompts
        if let index = prompts.firstIndex(where: { $0.id == prompt.id }) { prompts[index] = prompt }
        else { prompts.append(prompt) }
        value.polishingPrompts = prompts; value.selectedPolishingPromptID = prompt.id
        Task {
            await model.save(value)
            if model.error == nil { creating = false; resetDraft() }
        }
    }
}
