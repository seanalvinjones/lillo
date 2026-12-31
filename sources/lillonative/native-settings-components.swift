import SwiftUI

enum NativeCardLayout {
    static let horizontal: CGFloat = 16
    static let vertical: CGFloat = 12
    static let insets = EdgeInsets(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal)
}

struct NativeTableSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content.frame(maxWidth: .infinity, alignment: .leading)
            .background(NativePalette.surface(scheme))
            .clipShape(shape)
            .overlay { shape.strokeBorder(NativePalette.line(scheme), lineWidth: 1).allowsHitTesting(false) }
    }
}

/// One choice in the outlined capsule toggle that Appearance and MCP share.
struct NativeSegment: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    init(_ title: String, selected: Bool, action: @escaping () -> Void) {
        self.title = title; self.selected = selected; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(title).font(NativeTypography.body(12)).padding(.horizontal, 14).padding(.vertical, 10)
                .background(NativePalette.text(scheme).opacity(selected ? 0.06 : 0))
        }.buttonStyle(NativePlainButtonStyle()).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
struct NativeSegmentTrack: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        // Circular, because a continuous capsule draws stray ticks at its ends.
        let shape = RoundedRectangle(cornerRadius: 100, style: .circular)
        content.clipShape(shape).overlay { shape.strokeBorder(NativePalette.line(scheme), lineWidth: 1).allowsHitTesting(false) }
    }
}

/// Shared layout contract from the original SettingsGroup and SettingContainer.
struct NativeSettingsGroup<Content: View>: View {
    let title: String
    var description: String? = nil
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(NativeTypography.heading(20)).foregroundStyle(NativePalette.heading(scheme)).frame(height: 26)
                if let description { Text(description).font(NativeTypography.detail).foregroundStyle(.lilloSecondary).lineSpacing(3) }
            }
            VStack(alignment: .leading, spacing: 0, content: content)
                .modifier(NativeTableSurface())
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct NativeSettingRow<Control: View>: View {
    let title: String
    var description: String? = nil
    var descriptionAsHelp = false
    @ViewBuilder var control: () -> Control
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title).font(NativeTypography.body())
                    if descriptionAsHelp, let description { NativeSettingHelp(title: title, text: description) }
                }
                if !descriptionAsHelp, let description { Text(description).font(NativeTypography.detail).foregroundStyle(.lilloSecondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            control()
        }.padding(NativeCardLayout.insets).frame(minHeight: 56)
    }
}

private struct NativeSettingHelp: View {
    let title: String
    let text: String
    @State private var expanded = false
    var body: some View {
        Button { expanded.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: 12, weight: .medium))
                .foregroundStyle(.lilloSecondary).frame(width: 16, height: 20)
        }.buttonStyle(NativePlainButtonStyle()).help(text)
            .accessibilityLabel("More information about " + title)
            .popover(isPresented: $expanded) {
                Text(text).fixedSize(horizontal: false, vertical: true).padding(12).modifier(NativeMenuSurface())
            }
    }
}

/// The one look shared by every dropdown in Lillo.
struct NativeMenuSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.font(NativeTypography.detail).frame(width: 250)
            .background(NativePalette.background(scheme)).foregroundStyle(NativePalette.text(scheme))
    }
}

struct NativeMeetingOptionsMenu: View {
    @Binding var title: String
    @Binding var prompt: Bool
    @Binding var summarize: Bool
    let locked: Bool
    let importTranscript: () -> Void
    private func option(_ name: String, _ value: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Text(name).accessibilityHidden(true)
            Spacer(minLength: 8)
            Toggle(name, isOn: value).toggleStyle(NativeToggleStyle(showsLabel: false))
        }.padding(.horizontal, 12).padding(.vertical, 3)
    }
    var body: some View {
        VStack(spacing: 0) {
            TextField("Meeting name (optional)", text: $title).textFieldStyle(.plain).disabled(locked)
                .padding(.horizontal, 17).padding(.vertical, 13)
            NativeDivider()
            VStack(spacing: 2) {
                option("Ask to record calls", $prompt)
                option("Summarize automatically", $summarize)
            }.padding(5)
            NativeDivider()
            Button(action: importTranscript) {
                HStack {
                    Text("Import transcript…")
                    Spacer(minLength: 8)
                    Image(systemName: "doc.badge.plus")
                }.padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
            }.buttonStyle(NativeChoiceRowStyle()).disabled(locked).opacity(locked ? 0.45 : 1).padding(5)
        }.modifier(NativeMenuSurface())
    }
}

/// Capsule trigger and bounded searchable list, rather than the system popup bezel.
struct NativeChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    var fixedWidth: CGFloat? = nil
    var expand = false
    @State private var expanded = false
    @State private var query = ""
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @FocusState private var triggerFocused: Bool
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @State private var highlighted: Value?
    private var visibleOptions: [(Value, String)] { NativeChoiceNavigation.filtered(options, query: query) }
    private var label: String { options.first { $0.0 == selection }?.1 ?? "Choose" }
    private var controlWidth: CGFloat {
        if let fixedWidth { return max(100, fixedWidth) }
        return min(220, max(100, (options.map { ($0.1 as NSString).size(withAttributes: [.font: NativeTypography.editor(13)]).width }.max() ?? 64) + 36))
    }
    var body: some View {
        Button {
            query = ""
            highlighted = options.contains(where: { $0.0 == selection }) ? selection : options.first?.0
            expanded.toggle()
        } label: {
            HStack(spacing: 8) {
                Text(label).lineLimit(1).truncationMode(.middle).help(label)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
            }.font(NativeTypography.detail).padding(.horizontal, 11).frame(height: 34)
                .frame(width: expand ? nil : controlWidth).frame(maxWidth: expand ? .infinity : nil)
                .overlay { RoundedRectangle(cornerRadius: 19, style: .circular).strokeBorder(NativePalette.line(scheme), lineWidth: 1) }
                .contentShape(Capsule())
        }.buttonStyle(NativePlainButtonStyle()).focusable().focusEffectDisabled().focused($triggerFocused)
            .accessibilityLabel(title).accessibilityValue(label)
            .opacity(enabled ? 1 : 0.5)
            .popover(isPresented: $expanded, arrowEdge: .bottom) {
                VStack(spacing: 0) {
                    if options.count > 6 {
                        TextField("Search", text: $query).textFieldStyle(.plain).focused($searchFocused).padding(12)
                        NativeDivider()
                    }
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 2) {
                                if visibleOptions.isEmpty {
                                    Text("No matching options").foregroundStyle(.lilloSecondary).padding(12)
                                }
                                ForEach(visibleOptions, id: \.0) { item in
                                    Button { choose(item.0) } label: {
                                        HStack {
                                            Text(item.1).lineLimit(2)
                                            Spacer(minLength: 8)
                                            if selection == item.0 { Image(systemName: "checkmark") }
                                        }.padding(.horizontal, 12).padding(.vertical, 10)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(NativePalette.text(scheme).opacity(highlighted == item.0 ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8))
                                            .contentShape(Rectangle())
                                    }.buttonStyle(NativeChoiceRowStyle()).focusable(false).id(item.0)
                                        .accessibilityAddTraits(selection == item.0 ? .isSelected : [])
                                }
                            }.padding(5).background(NativeScrollChrome())
                        }.scrollIndicators(.hidden).frame(maxHeight: min(300, CGFloat(max(1, visibleOptions.count)) * 42 + 10))
                            .onChange(of: highlighted) { _, value in if let value { proxy.scrollTo(value, anchor: nil) } }
                    }
                }.modifier(NativeMenuSurface())
                    .focusable().focusEffectDisabled().focused($listFocused)
                    .onExitCommand { expanded = false; triggerFocused = true }
                    .task {
                        searchFocused = options.count > 6
                        listFocused = options.count <= 6
                    }
                    .onChange(of: query) { _, _ in
                        if !visibleOptions.contains(where: { $0.0 == highlighted }) { highlighted = visibleOptions.first?.0 }
                    }
                    .onKeyPress(.downArrow) { moveHighlight(1); return .handled }
                    .onKeyPress(.upArrow) { moveHighlight(-1); return .handled }
                    .onKeyPress(.return) {
                        if let value = NativeChoiceNavigation.committable(highlighted, in: visibleOptions) { choose(value) }
                        return .handled
                    }

            }
            .onChange(of: expanded) { _, value in if !value { triggerFocused = true } }
    }
    private func choose(_ value: Value) {
        guard visibleOptions.contains(where: { $0.0 == value }) else { return }
        selection = value; expanded = false; triggerFocused = true
    }
    private func moveHighlight(_ delta: Int) {
        highlighted = NativeChoiceNavigation.next(highlighted, in: visibleOptions, direction: delta)
    }
}

/// Selection follows the visible list, never a stale pre-search focus value.
enum NativeChoiceNavigation {
    static func filtered<Value>(_ options: [(Value, String)], query: String) -> [(Value, String)] {
        options.filter { query.isEmpty || $0.1.localizedCaseInsensitiveContains(query) }
    }
    static func next<Value: Equatable>(_ current: Value?, in options: [(Value, String)], direction: Int) -> Value? {
        guard !options.isEmpty else { return nil }
        guard let index = options.firstIndex(where: { $0.0 == current }) else {
            return direction < 0 ? options.last?.0 : options.first?.0
        }
        return options[(index + (direction < 0 ? -1 : 1) + options.count) % options.count].0
    }
    static func committable<Value: Equatable>(_ current: Value?, in options: [(Value, String)]) -> Value? {
        options.first(where: { $0.0 == current })?.0
    }
}

struct NativeChoiceRowStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(NativePalette.text(scheme).opacity(configuration.isPressed ? 0.08 : (hovered ? 0.04 : 0)), in: RoundedRectangle(cornerRadius: 8))
            .onHover { hovered = $0 }
            .lilloPointerCursor()
    }
}

struct NativeNotice: View {
    let message: String

    init(_ message: String) { self.message = message }

    var body: some View {
        Label(message, systemImage: "info.circle")
            .labelStyle(.titleAndIcon)
            .font(NativeTypography.caption)
            .foregroundStyle(.lilloSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
