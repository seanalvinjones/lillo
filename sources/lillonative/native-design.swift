import SwiftUI
import CoreText
import AppKit

enum NativeVisualAssets {
    static let station = Image(nsImage: image("lillo-station.webp") ?? NSImage(size: NSSize(width: 1, height: 1)))
    /// Use the two waves from the original vector lockup as a monochrome menu icon.
    static let menuBarBrandmark: NSImage = {
        let size = NSSize(width: 17, height: 12.5)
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
        NativeResources.root.flatMap { NSImage(contentsOf: $0.appendingPathComponent(name)) }
    }
}

/// Artwork, fonts and sounds. An app made by build-app.sh carries its own copy;
/// a plain `swift build` reads the copy SwiftPM puts beside the executable.
enum NativeResources {
    static let root: URL? = {
        if let packaged = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath: packaged.appendingPathComponent("lillo-museum.svg").path) { return packaged }
        return Bundle.module.resourceURL
    }()
}

/// Opens a folder in Finder. Saved paths are data, so a file or app is never launched.
enum NativeFolder {
    @MainActor static func open(_ url: URL) {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        guard values?.isDirectory == true, values?.isPackage != true else { return }
        NSWorkspace.shared.open(url)
    }
}

/// The original app's bundled fonts, not approximate system replacements.
@MainActor enum NativeTypography {
    private static let names: [String: String] = {
        guard let root = NativeResources.root else { return [:] }
        var names: [String: String] = [:]
        for file in ["inter-variable", "lt-museum-light"] {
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
        NSFont(name: (names["inter-variable"] ?? "Inter-Regular"), size: size) ?? .systemFont(ofSize: size)
    }
    // Keep ordinary labels and editable text at the same weight as the sidebar.
    static func paragraph(_ size: CGFloat) -> NSFont {
        let face = editor(size)
        let descriptor = face.fontDescriptor.addingAttributes([.variation: [NSNumber(value: 0x77676874): NSNumber(value: 365)]])
        return NSFont(descriptor: descriptor, size: size) ?? face
    }
    static func body(_ size: CGFloat = 14) -> Font { Font(paragraph(size)) }
    static let button = Font(NSFont(name: (names["inter-variable"] ?? "Inter-Regular") + "_Medium",
                                    size: 13) ?? editor(13))
    static let section = heading(24)
    static let detail = body(13)
    static func heading(_ size: CGFloat = 20) -> Font {
        .custom(names["lt-museum-light"] ?? "LTMuseum-Light", size: size)
    }
    static let caption = body(12)
}

enum NativePalette {
    static func secondary(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.72)
            : Color(red: 109/255, green: 103/255, blue: 94/255)
    }
    static func heading(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : text(scheme)
    }
    static func line(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 48/255, green: 48/255, blue: 48/255)
            : Color(red: 232/255, green: 212/255, blue: 199/255)
    }
    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 228/255, green: 228/255, blue: 228/255)
            : Color(red: 129/255, green: 120/255, blue: 108/255)
    }
    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 16/255) : Color(red: 1, green: 253/255, blue: 251/255)
    }
    static func track(_ scheme: ColorScheme, on: Bool) -> Color {
        if scheme == .dark {
            return on ? Color(white: 0.93) : Color(white: 0.22)
        }
        return on ? Color(red: 88/255, green: 72/255, blue: 62/255) : Color(red: 234/255, green: 219/255, blue: 209/255)
    }
    static func background(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .black : Color(red: 1, green: 248/255, blue: 244/255)
    }
    static func button(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.94) : Color(red: 69/255, green: 65/255, blue: 57/255)
    }
    static func text(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.96)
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
                Capsule().fill(NativePalette.track(scheme, on: configuration.isOn))
                    .overlay(alignment: .leading) {
                        Circle().fill(configuration.isOn && scheme == .dark ? Color(white: 0.12) : NativePalette.text(.dark))
                            .frame(width: 15, height: 15).shadow(color: .black.opacity(0.16), radius: 1, y: 1)
                            .offset(x: configuration.isOn ? 18 : 3)
                    }.frame(width: 36, height: 21).padding(.vertical, 5)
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
        }.font(NativeTypography.button)
            .padding(.horizontal, 13).padding(.vertical, primary ? 10 : 7)
            .frame(minHeight: primary ? 40 : nil)
            .background(primary ? NativePalette.button(scheme) : NativePalette.surface(scheme), in: shape)
            .overlay { shape.strokeBorder(primary ? Color.clear : NativePalette.line(scheme), lineWidth: 1) }
            .contentShape(shape)
            .opacity(enabled ? (configuration.isPressed ? 0.85 : 1) : 0.45)
            .lilloPointerCursor(enabled: enabled)
    }
}

/// Slim track and capsule thumb, with keyboard and VoiceOver adjustment.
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
        GeometryReader { geometry in
            let travel = max(1, geometry.size.width - 8)
            ZStack(alignment: .leading) {
                Capsule().fill(NativePalette.line(scheme)).frame(height: 4)
                Capsule().fill(NativePalette.text(scheme).opacity(0.68)).frame(width: 4 + travel * fraction, height: 4)
                Capsule().fill(NativePalette.text(scheme)).frame(width: 8, height: 20)
                    .overlay { Capsule().stroke(NativePalette.surface(scheme), lineWidth: 2) }
                    .offset(x: travel * fraction)
            }.frame(height: 32).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                focused = true
                set(bounds.lowerBound + min(1, max(0, (event.location.x - 4) / travel)) * (bounds.upperBound - bounds.lowerBound))
            })
        }.frame(minWidth: 110, idealWidth: 184, maxWidth: 184, minHeight: 32, maxHeight: 32)
            .overlay { if focused { RoundedRectangle(cornerRadius: 6).strokeBorder(NativePalette.accent(scheme), lineWidth: 1).allowsHitTesting(false) } }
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
    var range: ClosedRange<Double> = 0...100
    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(NativeTypography.body())
            Spacer(minLength: 8)
            NativeSlider(value: $value, in: range).accessibilityLabel(title)
            Text("\(Int(value.rounded()))%").font(NativeTypography.body())
                .foregroundStyle(.lilloSecondary).frame(width: 48, alignment: .trailing)
        }.padding(.vertical, 12)
    }
}
