import SwiftUI

struct NativeModelCatalog: View {
    @ObservedObject var models: NativeModelSettings
    @State private var language = "all"
    @State private var removing: NativeEngines.Model?
    @Environment(\.colorScheme) private var scheme
    private var languages: [String] { Array(Set(NativeEngines.Model.approved.flatMap(\.languages))) }
    private var languageOptions: [(String, String)] {
        [("all", "All Languages")] + languages.map { ($0, NativeModelCatalog.languageLabel($0)) }.sorted { $0.1 < $1.1 }
    }
    static func languageLabel(_ code: String, locale: Locale = .current) -> String {
        (code.contains("-") ? locale.localizedString(forIdentifier: code) : locale.localizedString(forLanguageCode: code)) ?? code
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Transcription Models").font(NativeTypography.heading()).foregroundStyle(NativePalette.heading(scheme))
                Text("Select a transcription model or download additional models. Different models offer varying levels of accuracy and speed.")
                    .font(NativeTypography.body(14)).foregroundStyle(.lilloSecondary).fixedSize(horizontal: false, vertical: true)
            }
            let filtered = NativeEngines.Model.approved.filter { $0.supports(language: language) }
            VStack(alignment: .leading, spacing: 24) {
                ForEach([true, false], id: \.self) { local in
                    let group = filtered.filter { (models.downloaded.contains($0) || models.preparing == $0) == local }
                        .sorted { $0 == models.selected && $1 != models.selected }
                    if local || !group.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text(local ? "Downloaded Models" : "Available to Download")
                                    .font(NativeTypography.body(14, weight: .medium)).foregroundStyle(.lilloSecondary)
                                Spacer(minLength: 12)
                                if local {
                                    NativeChoice(title: "Filter by language", selection: $language, options: languageOptions, fixedWidth: 210)
                                }
                            }
                            ForEach(group) { model in
                                NativeModelCard(model: model,
                                    active: models.selected == model && models.engineAvailable && models.downloaded.contains(model),
                                    downloaded: models.downloaded.contains(model),
                                    preparing: models.preparing == model,
                                    disabled: models.preparing != nil,
                                    canRemove: models.selected != model && models.preparing == nil,
                                    preparationLabel: preparationLabel,
                                    select: { Task { await models.select(model) } },
                                    remove: { removing = model }, cancel: { models.cancelPreparation() })
                            }
                        }
                    }
                }
            }
            if filtered.isEmpty { Text("No models match this filter.").foregroundStyle(.lilloSecondary) }
            if models.preparing != nil {
                Text("First-time preparation can take several minutes. Your current model stays selected until preparation succeeds.")
                    .font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
            }
            if let error = models.error { Text(error).font(NativeTypography.caption).foregroundStyle(.red).textSelection(.enabled) }
        }.onAppear { models.refreshDownloads() }
            .confirmationDialog("Remove model download?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
                if let model = removing {
                    Button("Move " + model.label + " to Trash", role: .destructive) { models.removeDownload(model); removing = nil }
                }
                Button("Cancel", role: .cancel) { removing = nil }
            } message: {
                Text("Your recordings and transcripts will stay in Lillo. You can download this model again later.")
            }
    }
    private var preparationLabel: String {
        guard let progress = models.progress else { return "Preparing model…" }
        switch progress.phase {
        case "checking": return "Checking model files…"
        case "downloading":
            if let completed = progress.completed, let total = progress.total, total > 0 {
                return "Downloading model files: \(completed) of \(total)"
            }
            return "Model files available. Preparing…"
        default: return "Preparing model for your Mac…"
        }
    }
}

struct NativeModelCard: View {
    let model: NativeEngines.Model
    var active: Bool
    var downloaded: Bool
    var preparing: Bool
    var disabled: Bool
    var canRemove: Bool
    var showRemoval = true
    var preparationLabel: String
    var select: () -> Void
    var remove: () -> Void
    var cancel: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                Button(action: select) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 16) {
                            VStack(alignment: .leading, spacing: 3) {
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 12) { name; badge }
                                    VStack(alignment: .leading, spacing: 4) { name; badge }
                                }
                                Text(model.description)
                                    .font(NativeTypography.body(14)).foregroundStyle(.lilloSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            VStack(spacing: 4) {
                                rating("accuracy", value: model.accuracy)
                                rating("speed", value: model.speed)
                            }
                        }
                        Rectangle().fill(NativePalette.text(scheme).opacity(0.16)).frame(height: 1)
                        HStack {
                            Label(model.languages.count == 1 ? "English" : "Multi-language", systemImage: "globe").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                            Spacer()
                            if !downloaded && !preparing {
                                Label("Download", systemImage: "arrow.down.to.line").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                            } else if downloaded { Text("Delete").hidden().accessibilityHidden(true) }
                        }.frame(height: 20)
                    }.padding(.horizontal, 16).padding(.vertical, 12)
                        .contentShape(RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(NativePlainButtonStyle()).disabled(disabled)
                    .accessibilityLabel((active ? "Active model: " : downloaded ? "Select " : "Download ") + model.label)
                if downloaded && showRemoval {
                    Button(action: remove) { Label("Delete", systemImage: "trash").font(NativeTypography.caption) }
                        .buttonStyle(NativeBorderlessButtonStyle()).foregroundStyle(.lilloSecondary)
                        .disabled(!canRemove).padding(.trailing, 16).padding(.bottom, 12)
                        .accessibilityLabel("Remove " + model.label + " download")
                        .help(canRemove ? "Move model download to Trash" : "Select another model before removing this download.")
                }
            }
            if preparing {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(preparationLabel).font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                    Spacer()
                    Button("Cancel", action: cancel)
                }.padding(.horizontal, 16).padding(.bottom, 12)
            }
        }
        .background(NativePalette.text(scheme).opacity(hovered && !disabled ? 0.06 : active ? 0.04 : 0), in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(active ? NativePalette.text(scheme).opacity(0.25) : NativePalette.line(scheme), lineWidth: 1) }
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.2), value: hovered)
    }
    private var name: some View { Text(model.label).font(NativeTypography.body(16, weight: .medium)).foregroundStyle(NativePalette.text(scheme)) }
    @ViewBuilder private var badge: some View {
        if active {
            Label("Active", systemImage: "checkmark").font(NativeTypography.body(12, weight: .medium))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(NativePalette.text(scheme).opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
        }
    }
    private func rating(_ label: String, value: Double) -> some View {
        HStack(spacing: 8) {
            Text(label).font(NativeTypography.caption).foregroundStyle(.lilloSecondary).frame(width: 56, alignment: .trailing)
            Capsule().fill(NativePalette.accent(scheme).opacity(0.2)).frame(width: 60, height: 6)
                .overlay(alignment: .leading) { Capsule().fill(NativePalette.accent(scheme)).frame(width: 60 * value, height: 6) }
        }.accessibilityElement(children: .ignore).accessibilityLabel(label + " rating").accessibilityValue("\(Int(value * 100)) out of 100")
    }
}
