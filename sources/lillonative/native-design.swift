import SwiftUI
import CoreText
import AppKit

enum NativeVisualAssets {
    /// Use the two waves from the original vector lockup as a monochrome menu icon.
    static let menuBarBrandmark: NSImage = {
        let size = NSSize(width: 19, height: 14)
        let mark = NSImage(size: size, flipped: false) { bounds in
            guard let source = image("lillo-official.svg") else { return false }
            let crop = NSRect(x: 0, y: 0, width: source.size.width * 853 / 2488, height: source.size.height)
            let width = bounds.height * 853 / 663
            source.draw(in: NSRect(x: (bounds.width - width) / 2, y: 0, width: width, height: bounds.height),
                        from: crop, operation: .sourceOver, fraction: 1)
            return true
        }
        mark.isTemplate = true
        mark.accessibilityDescription = "Lillo"
        return mark
    }()

    static func image(_ name: String) -> NSImage? {
        NSImage(contentsOf: Bundle.module.resourceURL!.appendingPathComponent(name))
    }
}

/// The original app's bundled fonts, not approximate system replacements.
@MainActor enum NativeTypography {
    private static let names: [String: String] = {
        let root = Bundle.module.resourceURL!
        var names: [String: String] = [:]
        for file in ["inter-variable", "corben-regular"] {
            let url = root.appendingPathComponent(file + ".ttf")
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            if let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
               let descriptor = descriptors.first(where: { (CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String) == "Inter-Regular" }) ?? descriptors.first,
               let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String {
                names[file] = name
            }
        }
        return names
    }()
    static var loadedOriginalFonts: Bool { names.count == 2 }
    static func editor(_ size: CGFloat = 13) -> NSFont {
        NSFont(name: (names["inter-variable"] ?? "Inter-Regular") + "_Light", size: size) ?? .systemFont(ofSize: size, weight: .light)
    }
    static func body(_ size: CGFloat = 14, weight: Font.Weight = .regular) -> Font {
        let regular = names["inter-variable"] ?? "Inter-Regular"
        let face: String
        switch weight {
        case .medium: face = regular
        case .semibold: face = regular + "_Medium"
        case .bold: face = regular + "_SemiBold"
        case .light: face = regular + "_Thin"
        default: face = regular + "_Light"
        }
        return Font(NSFont(name: face, size: size) ?? editor(size))
    }
    static func heading(_ size: CGFloat = 20) -> Font {
        .custom(names["corben-regular"] ?? "Corben-Regular", size: size)
    }
    static let caption = body(12)
}

enum NativePalette {
    static func secondary(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 181/255, green: 170/255, blue: 158/255)
            : Color(red: 109/255, green: 103/255, blue: 94/255)
    }
    static func heading(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.78) : Color(red: 98/255, green: 92/255, blue: 82/255)
    }
    static func line(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 81/255, green: 74/255, blue: 65/255)
            : Color(red: 232/255, green: 212/255, blue: 199/255)
    }
    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 169/255, green: 155/255, blue: 141/255)
            : Color(red: 129/255, green: 120/255, blue: 108/255)
    }
    static func knob(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 223/255, green: 211/255, blue: 199/255) : background(.light)
    }
    static func fill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 69/255, green: 63/255, blue: 55/255).opacity(0.8)
            : accent(.light).opacity(0.57)
    }
    static func background(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 16/255, green: 16/255, blue: 16/255)
            : Color(red: 1, green: 242/255, blue: 235/255)
    }
    static func text(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 1, green: 248/255, blue: 242/255)
            : Color(red: 41/255, green: 39/255, blue: 33/255)
    }
}

struct NativeSecondaryStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color { NativePalette.secondary(environment.colorScheme) }
}
extension ShapeStyle where Self == NativeSecondaryStyle {
    static var lilloSecondary: NativeSecondaryStyle { NativeSecondaryStyle() }
}

/// macOS does not apply a pointing-hand cursor to SwiftUI buttons by default.
/// Keep the cursor rect local to the rendered control so noninteractive text
/// retains the normal arrow/I-beam behavior.
struct NativePointerCursor: NSViewRepresentable {
    var enabled = true
    final class Probe: NSView {
        var enabled = true { didSet { window?.invalidateCursorRects(for: self) } }
        override func resetCursorRects() {
            super.resetCursorRects()
            if enabled { addCursorRect(bounds, cursor: .pointingHand) }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Probe {
        let view = Probe(frame: .zero)
        view.enabled = enabled
        return view
    }
    func updateNSView(_ view: Probe, context: Context) { view.enabled = enabled }
}

extension View {
    func lilloPointerCursor(enabled: Bool = true) -> some View {
        overlay { NativePointerCursor(enabled: enabled).allowsHitTesting(false) }
    }

    /// Keep long editable titles clear of trailing actions without a hard clip.
    func lilloTrailingTextFade() -> some View {
        mask {
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: 0.86),
                .init(color: .clear, location: 1)
            ], startPoint: .leading, endPoint: .trailing)
        }
    }
}

struct NativePlainButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
            .contentShape(Rectangle())
            .lilloPointerCursor(enabled: enabled)
    }
}

struct NativeBorderlessButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(enabled ? (configuration.isPressed ? 0.68 : 1) : 0.45)
            .contentShape(Rectangle())
            .lilloPointerCursor(enabled: enabled)
    }
}

/// Matches App.css .control-toggle, retaining native keyboard/accessibility behavior.
struct NativeToggleStyle: ToggleStyle {
    var showsLabel = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 16) {
            if showsLabel {
                configuration.label
                Spacer(minLength: 12)
            }
            Button { withAnimation(.easeOut(duration: 0.23)) { configuration.isOn.toggle() } } label: {
                Capsule().fill(configuration.isOn ? NativePalette.fill(scheme) : Color.clear)
                    .overlay { Capsule().strokeBorder(NativePalette.line(scheme), lineWidth: 1) }
                    .overlay(alignment: .leading) {
                        Capsule().fill(NativePalette.knob(scheme)).frame(width: 24, height: 18)
                            .offset(x: configuration.isOn ? 25 : 5)
                    }.frame(width: 56, height: 28)
            }.buttonStyle(NativePlainButtonStyle())
                .accessibilityLabel(Text("Toggle"))
        }
        .opacity(enabled ? 1 : 0.5)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

struct NativeControlButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 100, style: .circular)
        Group {
            if primary { configuration.label.foregroundStyle(NativePalette.background(scheme)) }
            else { configuration.label }
        }.font(NativeTypography.body(13, weight: .medium))
            .padding(.horizontal, primary ? 24 : 14).padding(.vertical, primary ? 13 : 7)
            .frame(minHeight: primary ? 48 : nil)
            .background(primary ? NativePalette.text(scheme) : NativePalette.text(scheme).opacity(configuration.isPressed ? 0.10 : 0.04), in: shape)
            .overlay { shape.strokeBorder(primary ? Color.clear : NativePalette.line(scheme), lineWidth: 1) }
            .contentShape(shape)
            .opacity(enabled ? (configuration.isPressed ? 0.85 : 1) : 0.45)
            .lilloPointerCursor(enabled: enabled)
    }
}

/// The original 150-point capsule slider, with keyboard and VoiceOver adjustment.
struct NativeSlider: View {
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let step: Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    init(value: Binding<Double>, in bounds: ClosedRange<Double>, step: Double = 1) {
        _value = value; self.bounds = bounds; self.step = step
    }
    private var fraction: Double { min(1, max(0, (value - bounds.lowerBound) / (bounds.upperBound - bounds.lowerBound))) }
    private func set(_ proposed: Double) {
        guard enabled else { return }
        value = min(bounds.upperBound, max(bounds.lowerBound, (proposed / step).rounded() * step))
    }
    var body: some View {
        Capsule().fill(Color.primary.opacity(0.10))
            .overlay(alignment: .leading) {
                Capsule().fill(NativePalette.fill(scheme)).frame(width: 28 + 116 * fraction, height: 24).offset(x: 3)
            }
            .overlay(alignment: .leading) {
                Capsule().fill(NativePalette.knob(scheme)).frame(width: 24, height: 18).offset(x: 5 + 116 * fraction)
            }
            .overlay { Capsule().strokeBorder(focused ? NativePalette.accent(scheme) : NativePalette.line(scheme), lineWidth: focused ? 2 : 1) }
            .frame(width: 150, height: 28).contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                focused = true
                set(bounds.lowerBound + min(1, max(0, (event.location.x - 17) / 116)) * (bounds.upperBound - bounds.lowerBound))
            })
            .focusable(enabled).focused($focused).focusEffectDisabled()
            .onKeyPress(.leftArrow) { set(value - step); return .handled }
            .onKeyPress(.rightArrow) { set(value + step); return .handled }
            .accessibilityRepresentation { Slider(value: $value, in: bounds, step: step) }
            .opacity(enabled ? 1 : 0.5)
            .lilloPointerCursor(enabled: enabled)
    }
}

struct NativePercentageRow: View {
    let title: String
    @Binding var value: Double
    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(NativeTypography.body(14, weight: .medium))
            Spacer(minLength: 8)
            NativeSlider(value: $value, in: 0...100).accessibilityLabel(title)
            Text("\(Int(value.rounded()))%").font(NativeTypography.caption).monospacedDigit()
                .foregroundStyle(.lilloSecondary).frame(width: 36, alignment: .trailing)
        }.padding(.vertical, 12)
    }
}
