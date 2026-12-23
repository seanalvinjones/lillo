import SwiftUI
import AppKit

private struct NativeMeetingHoverKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var nativeMeetingHovered: Bool {
        get { self[NativeMeetingHoverKey.self] }
        set { self[NativeMeetingHoverKey.self] = newValue }
    }
}
struct NativeMeetingSurface: ViewModifier {
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.padding(.horizontal, 22).padding(.vertical, 15)
            .contentShape(Rectangle())
            .background(NativePalette.text(scheme).opacity(hovered ? 0.025 : 0))
            .overlay(alignment: .bottom) { NativeDivider().allowsHitTesting(false) }
            .environment(\.nativeMeetingHovered, hovered)
            .onHover { hovered = $0 }
    }
}

/// SwiftUI's indicator preference can still reserve a gutter when macOS is set
/// to always show scroll bars. Apply it to this scroll view only, not globally.
struct NativeScrollChrome: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }
        override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); apply() }
        func apply() {
            guard let scroll = enclosingScrollView else { return }
            scroll.scrollerStyle = .overlay
            scroll.hasVerticalScroller = false
            scroll.hasHorizontalScroller = false
        }
    }
    func makeNSView(context: Context) -> Probe { Probe(frame: .zero) }
    func updateNSView(_ view: Probe, context: Context) {
        view.apply()
        DispatchQueue.main.async { [weak view] in view?.apply() }
    }
}

/// Restore the original app's soft top/bottom content fade while keeping the
/// sidebar fully opaque and interactive.
struct NativeContentFade: ViewModifier {
    func body(content: Content) -> some View {
        content.mask {
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.035),
                .init(color: .black, location: 0.965),
                .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }
    }
}

enum NativePage: String, CaseIterable, Identifiable {
    case general = "General", models = "Models", meetings = "Meetings"
    case appearance = "Appearance", advanced = "Advanced", polishing = "Polishing", history = "History"
    case mcp = "MCP"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .models: "square.stack.3d.up"
        case .meetings: "person.2"
        case .appearance: "paintpalette"
        case .advanced: "gearshape"
        case .polishing: "sparkles"
        case .history: "clock.arrow.circlepath"
        case .mcp: "puzzlepiece.extension"
        }
    }
    var originalIcon: String {
        switch self {
        case .general: "SlidersHorizontal"
        case .models: "Layers"
        case .meetings: "Users"
        case .appearance: "Palette"
        case .advanced: "Cog"
        case .polishing: "WandSparkles"
        case .history: "History"
        case .mcp: "MCP"
        }
    }
}

struct NativeWorkspaceView: View {
    @ObservedObject private var appearance = NativeAppearance.shared
    @Environment(\.colorScheme) private var scheme
    @State private var page: NativePage = .general
    var body: some View {
        HStack(spacing: 0) {
            ScrollView { VStack(alignment: .leading, spacing: 3) {
                NativeBrand().frame(width: 94, height: 27).padding(.leading, 11).padding(.top, 69).padding(.bottom, 25)
                ForEach(NativePage.allCases) { item in
                    Button { page = item } label: {
                        HStack(spacing: 11) {
                            NativeSidebarIcon(name: item.originalIcon).frame(width: 18, height: 18)
                            Text(item.rawValue)
                        }
                            .font(NativeTypography.body())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 11).frame(height: 39)
                            .contentShape(RoundedRectangle(cornerRadius: 11))
                    }
                    .buttonStyle(NativeNavigationStyle(selected: page == item))
                    .accessibilityAddTraits(page == item ? .isSelected : [])
                }
                Spacer(minLength: 20)
            }.padding(.horizontal, 12).padding(.bottom, 18).frame(width: 184).padding(.leading, 7) }.scrollIndicators(.hidden).frame(width: 191)
            Rectangle().fill(LinearGradient(stops: NativeDivider.stops(scheme),
                startPoint: .top, endPoint: .bottom)).frame(width: 1)
            Group {
                switch page {
                case .mcp: NativeMCPView()
                case .meetings: NativeLibraryView(section: .meetings, embedded: true)
                case .history: NativeLibraryView(section: .dictations, embedded: true)
                default: NativeSettingsView(page: page).id(page)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(NativeContentFade())
        }
        .font(NativeTypography.body())
        .tint(NativePalette.accent(scheme))
        .toggleStyle(NativeToggleStyle())
        .buttonStyle(NativeControlButtonStyle())
        .foregroundStyle(NativePalette.text(scheme))
        .background(NativeWindowMaterial(opacity: scheme == .light ? 100 : appearance.windowOpacity, dark: scheme == .dark))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1).allowsHitTesting(false) }
        .preferredColorScheme(appearance.colorScheme)
    }
}

private struct NativeNavigationStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        NativeNavigationLabel(configuration: configuration, selected: selected)
    }
    private struct NativeNavigationLabel: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @State private var hovered = false
        @Environment(\.colorScheme) private var scheme
        var body: some View {
            configuration.label
                .foregroundStyle(scheme == .light && selected ? NativePalette.background(.light) : selected || hovered ? NativePalette.text(scheme) : NativePalette.secondary(scheme))
                .background(scheme == .light
                    ? NativePalette.text(.light).opacity(selected ? 1 : hovered ? 0.08 : 0)
                    : NativePalette.text(scheme).opacity(selected ? 0.10 : hovered ? 0.06 : 0),
                    in: RoundedRectangle(cornerRadius: 11))
                .opacity(configuration.isPressed ? 0.75 : 1)
                .onHover { hovered = $0 }
                .lilloPointerCursor()
        }
    }
}

struct NativeBrand: View {
    @Environment(\.colorScheme) private var scheme
    private static let logo = NativeVisualAssets.image("lillo-museum.svg")
    var body: some View {
        Group {
            if let logo = Self.logo {
                Image(nsImage: logo).resizable().renderingMode(.template).scaledToFit()
            } else {
                Text("lillo").font(NativeTypography.heading(24))
            }
        }.foregroundStyle(NativePalette.heading(scheme))
            .accessibilityElement(children: .ignore).accessibilityLabel("Lillo")
    }
}
