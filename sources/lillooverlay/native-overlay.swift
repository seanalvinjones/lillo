import AppKit
import SwiftUI

public typealias VoidCallback = @convention(c) () -> Void
public typealias PositionCallback = @convention(c) (Double, Double) -> Void

private enum LillAction { case dictate, meeting }
private var actionCallback: ((LillAction) -> Void)?
private var cancelCallback: VoidCallback?
private var savePositionCallback: PositionCallback?
private var resetPositionCallback: VoidCallback?
private let processingDotCount = 3
private let waveBarCount = 9
private let waveWidth: Double = 51
private let ribbonFeatherInset: CGFloat = 20
private let ribbonFeatherBlur: CGFloat = 6
private let ribbonBackdropInset = ribbonFeatherInset
private let ribbonBackdropFeatherBlur = ribbonFeatherBlur
private enum LillHoverLayout {
    static let width: CGFloat = 104
    static let inset: CGFloat = 18
    static let actionWidth: CGFloat = 32
    static let offset = width / 2 - inset
    static let gap = 2 * offset - actionWidth
}

private let panelWidth: CGFloat = 390
private let panelHeight: CGFloat = 187
private let panelExtraX: CGFloat = 35
private let panelExtraTop: CGFloat = 18
let ribbonBackdropBlurOpacity = 1.0

public enum LilloOverlayPosition: String, CaseIterable, Sendable {
    case none, bottom, top
    public var title: String { switch self { case .none: "Hidden"; case .bottom: "Bottom"; case .top: "Top" } }
    public func origin(in frame: CGRect, panelSize: CGSize) -> CGPoint {
        CGPoint(x: frame.midX - panelSize.width / 2,
                y: self == .top ? frame.maxY - panelSize.height - 8 : frame.minY + 22)
    }
}

private var configuredPosition: LilloOverlayPosition = .bottom

private struct OverlayStyle {
    var width = 90.0
    var recordingHeight = 48.0
    var processingHeight = 40.0
    var backgroundOpacity = 0.4
    var blur = 30.0
    var glassFillOpacity = 0.08
    var rimHighlightOpacity = 0.7
}

private final class OverlayModel: ObservableObject {
    @Published var phase = "recording"
    @Published var scale = 1.0
    @Published var levels = Array(repeating: 0.0, count: 12)
    @Published var words: [String] = [] {
        didSet { if !pruning { updateLines(previous: oldValue) } }
    }
    private var pruning = false
    private(set) var wrappedLines: [[String]] = [[]]
    private(set) var firstLineID = 0
    @Published var style = OverlayStyle()
    @Published var hovered = false
    @Published var hoveredAction: LillAction?
    @Published var dragging = false

    @Published var meetingActive = false
    func actions(on drag: OverlayDragCoordinator) -> Bool {
        phase == "idle" && hovered && !dragging && hoverOwner == ObjectIdentifier(drag)
    }
    @Published var hoverOwner: ObjectIdentifier?
    /// Listening and polishing can both be discarded until text is pasted.
    var cancellable: Bool { ["recording", "processing", "polishing"].contains(phase) }
    var expanded: Bool { cancellable && hovered && !dragging }
    func expanded(on drag: OverlayDragCoordinator) -> Bool {
        expanded && hoverOwner == ObjectIdentifier(drag)
    }
    func width(on drag: OverlayDragCoordinator) -> CGFloat {
        if actions(on: drag) { return LillHoverLayout.width }
        return pillWidth - (expanded && !expanded(on: drag) ? 20 : 0)
    }

    var pillWidth: Double {
        if phase == "idle" { return 54 }
        let label: String
        let accessoryWidth: Double
        switch phase {
        case "recording":
            label = "Listening"
            accessoryWidth = waveWidth
        case "pasted":
            label = "Pasted"
            accessoryWidth = 16
        case "pasting":
            label = "Pasting"
            accessoryWidth = 20
        default:
            label = "Polishing"
            accessoryWidth = 20
        }
        let labelWidth = (label as NSString).size(
            withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]
        ).width
        let widthAdjustment = style.width - 85
        return min(260, 36 + accessoryWidth + 10 + labelWidth + widthAdjustment + (expanded ? 20 : 0))
    }

    var pillHeight: Double {
        phase == "idle" ? 28 : (phase == "recording" ? style.recordingHeight : style.processingHeight)
    }

    var pillOffset: Double { expanded ? -10 : 0 }
    var contentOffset: Double { expanded ? 10 : 0 }

    private func updateLines(previous: [String]) {
        let appendOnly = words.count >= previous.count && words.starts(with: previous)
        if !appendOnly { firstLineID += wrappedLines.count; wrappedLines = [[]] }
        // Meter updates must not remeasure the complete transcript. Only a new
        // word or a recognizer revision changes the line layout.
        for word in words.dropFirst(appendOnly ? previous.count : 0) {
            let candidate = (wrappedLines[wrappedLines.count - 1] + [word]).joined(separator: " ")
            let width = (candidate as NSString).size(
                withAttributes: [.font: NSFont.systemFont(ofSize: 13)]
            ).width
            if width > 306, !wrappedLines[wrappedLines.count - 1].isEmpty {
                wrappedLines.append([])
            }
            wrappedLines[wrappedLines.count - 1].append(word)
        }
        // Keep the visible pair plus one outgoing line. Preserve absolute IDs
        // so removing offscreen history never recreates/fades the visible lines.
        if wrappedLines.count > 3 {
            let removed = wrappedLines.count - 3
            firstLineID += removed
            wrappedLines.removeFirst(removed)
            pruning = true
            words = wrappedLines.flatMap { $0 }
            pruning = false
        }
    }
}

/// Inline rendering of the actual Lill, without a panel, recording, callbacks,
/// cursor changes or other live-overlay interaction.
public struct LilloAppearancePreview: View {
    private let model: OverlayModel
    private let drag = OverlayDragCoordinator()
    private let scene: Image?
    private let sceneSize: CGSize
    public init(phase: String, width: Double, recordingHeight: Double, processingHeight: Double,
                backgroundOpacity: Double, blur: Double, glassFillOpacity: Double, rimHighlightOpacity: Double,
                scene: Image? = nil, sceneSize: CGSize = .zero) {
        self.scene = scene
        self.sceneSize = sceneSize
        let model = OverlayModel()
        model.phase = phase
        model.levels = [0.1, 0.35, 0.65, 0.25, 0.8, 0.5, 0.2, 0.6, 0.3, 0.15, 0.4, 0.2]
        model.style = OverlayStyle(width: width, recordingHeight: recordingHeight, processingHeight: processingHeight,
            backgroundOpacity: backgroundOpacity, blur: blur, glassFillOpacity: glassFillOpacity, rimHighlightOpacity: rimHighlightOpacity)
        self.model = model
    }
    public var body: some View {
        LillPill(model: model, drag: drag, interactive: false, scene: scene, sceneSize: sceneSize)
            .allowsHitTesting(false).padding(.vertical, 26).padding(.horizontal, 32)
            .accessibilityLabel("The Lill Appearance Preview")
    }
}

#if DEBUG
func lilloTestPillWidth(phase: String, styleWidth: Double, hovered: Bool = false) -> Double {
    let model = OverlayModel()
    model.phase = phase
    model.style.width = styleWidth
    model.hovered = hovered
    return model.pillWidth
}

func lilloTestPillHeight(phase: String) -> Double {
    let model = OverlayModel()
    model.phase = phase
    return model.pillHeight
}

func lilloTestWaveBarCount() -> Int {
    waveBarCount
}

func lilloTestHoverNetContentShift() -> Double {
    let model = OverlayModel()
    model.hovered = true
    return model.pillOffset + model.contentOffset
}

func lilloTestProcessingDotCount() -> Int { processingDotCount }

func lilloTestRibbonUsesFeatherMask() -> Bool {
    ribbonFeatherInset > 0 && ribbonFeatherBlur > 0
}

func lilloTestRibbonBackdropBlurOpacity() -> Double { ribbonBackdropBlurOpacity }

func lilloTestRibbonUsesSeparateBackdropFeather() -> Bool {
    ribbonBackdropInset == ribbonFeatherInset && ribbonBackdropFeatherBlur == ribbonFeatherBlur
}
#endif

private struct BackdropBlur: NSViewRepresentable {
    let radius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .hudWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.alphaValue = min(1, max(0.2, radius / 30.0))
    }
}

private struct WaveBars: View {
    let levels: [Double]

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<waveBarCount, id: \.self) { index in
                let sample = index * max(0, levels.count - 1) / (waveBarCount - 1)
                let value = levels.indices.contains(sample) ? levels[sample] : 0
                Capsule()
                    .fill(Color.white.opacity(0.88))
                    .frame(width: 3, height: 4 + pow(value, 0.82) * 10)
                    .animation(.linear(duration: 0.09), value: value)
            }
        }
        .frame(width: waveWidth, height: 20)
    }
}

private struct ProcessingDots: View {
    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<processingDotCount, id: \.self) { index in
                Circle()
                    .fill(Color.white.opacity(pulsing ? 1 : 0.35))
                    .frame(width: 4, height: 4)
                    .offset(y: pulsing ? -1 : 1)
                    .animation(
                        .easeInOut(duration: 0.5)
                            .repeatForever(autoreverses: true)
                            .delay(Double(index) * 0.15),
                        value: pulsing
                    )
            }
        }
        .frame(width: 20, height: 10)
        .onAppear { pulsing = true }
    }
}

private struct RibbonFeatherMask: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color.white)
            .padding(.horizontal, ribbonFeatherInset)
            .padding(.vertical, 16)
            .blur(radius: ribbonFeatherBlur)
    }
}

private struct RibbonBackdropMask: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color.white)
            .padding(.horizontal, ribbonBackdropInset)
            .padding(.vertical, 16)
            .blur(radius: ribbonBackdropFeatherBlur)
    }
}

func lilloRibbonActiveWordStart(_ words: [String]) -> Double {
    guard words.count > 1 else { return 0 }
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .regular)]
    let width = (words.joined(separator: " ") as NSString).size(withAttributes: attributes).width
    let prefix = ((words.dropLast().joined(separator: " ") + " ") as NSString).size(withAttributes: attributes).width
    return width > 0 ? min(1, max(0, prefix / width)) : 0
}

private struct RibbonLine: View {
    let words: [String]
    let active: Bool
    let delayed: Bool
    @State private var revealed = false

    var body: some View {
        // One text node retains its identity when a new line becomes active.
        // Swapping separate active/history branches during the scroll animation
        // briefly cross-faded two copies of the outgoing line.
        Text(words.joined(separator: " "))
            .foregroundStyle(LinearGradient(stops: [
                .init(color: .white.opacity(0.58), location: 0),
                .init(color: .white.opacity(active ? 1 : 0.58), location: active ? lilloRibbonActiveWordStart(words) : 1),
                .init(color: .white.opacity(active ? 1 : 0.58), location: 1)
            ], startPoint: .leading, endPoint: .trailing))
            .contentTransition(.identity)
            .fixedSize(horizontal: true, vertical: false)
            .opacity(revealed ? 1 : 0)
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + (delayed ? 0.64 : 0)) {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { revealed = true }
                }
            }
    }
}

private struct DictationRibbon: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        let lines = model.wrappedLines
        let firstLineID = model.firstLineID
        let backdropHeight = lilloRibbonBackdropHeight(lineCount: lines.count)
        ZStack {
            ZStack {
                BackdropBlur(radius: model.style.blur)
                    .opacity(ribbonBackdropBlurOpacity)
                    .mask(RibbonBackdropMask())
                Color.black.opacity(0.28).mask(RibbonFeatherMask())
            }
            .frame(width: panelWidth, height: backdropHeight)
            .offset(y: (92 - backdropHeight) / 2)

            ZStack(alignment: .topLeading) {
                ForEach(Array(lines.indices.suffix(2)).map { firstLineID + $0 }, id: \.self) { lineID in
                    let index = lineID - firstLineID
                    RibbonLine(words: lines[index], active: index == lines.count - 1, delayed: index > 0)
                        .font(.system(size: 13, weight: .regular, design: .default))
                        .lineLimit(1)
                        .frame(height: 20, alignment: .leading)
                        .offset(y: index == lines.count - 1 ? 23 : 0)
                        .transition(.identity)
                }
            }
            .frame(width: 306, height: 43, alignment: .topLeading)
        }
        .frame(width: panelWidth, height: 92)
        .animation(.timingCurve(0.16, 1, 0.3, 1, duration: 0.64), value: model.firstLineID + lines.count)
        .allowsHitTesting(false)
    }
}

func lilloRibbonVisible(phase: String, hasWords: Bool) -> Bool {
    phase == "recording" && hasWords
}

func lilloRibbonBackdropHeight(lineCount: Int) -> CGFloat {
    lineCount > 1 ? 92 : 69
}

private final class CancelHitView: NSView {
    var cancel: () -> Void = { closeLill() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { cancel() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

private struct ImmediateCancelTarget: NSViewRepresentable {
    func makeNSView(context: Context) -> CancelHitView { CancelHitView() }
    func updateNSView(_ view: CancelHitView, context: Context) {}
}

private struct LillPill: View {
    @ObservedObject var model: OverlayModel
    let drag: OverlayDragCoordinator
    var interactive = true
    var scene: Image? = nil
    var sceneSize: CGSize = .zero

    var body: some View {
        // Keep the rim at 45° in screen space, regardless of the pill's aspect ratio.
        let rimDiagonal = (model.width(on: drag) + model.pillHeight) / 4
        ZStack(alignment: .leading) {
            HStack(spacing: 10) {
                Group {
                    switch model.phase {
                    case "idle":
                        Capsule().fill(model.meetingActive ? Color.red : .white.opacity(0.82))
                            .frame(width: 30, height: 4)
                            .accessibilityLabel(model.meetingActive ? "Recording meeting" : "Lillo idle")
                            .overlay {
                                if model.actions(on: drag) {
                                    HStack(spacing: LillHoverLayout.gap) {
                                        Image(systemName: "mic.fill")
                                            .foregroundColor(.white.opacity(model.hoveredAction == .dictate ? 1 : 0.62))
                                            .accessibilityLabel("Dictate")
                                            .frame(width: LillHoverLayout.actionWidth, height: 26)
                                        Image(systemName: model.meetingActive ? "stop.circle.fill" : "person.2.fill")
                                            .foregroundColor(model.hoveredAction == .meeting ? .white : (model.meetingActive ? .red : .white.opacity(0.62)))
                                            .accessibilityLabel(model.meetingActive ? "Stop meeting" : "Record meeting")
                                            .frame(width: LillHoverLayout.actionWidth, height: 26)
                                    }
                                    .font(.system(size: 14, weight: .medium))
                                    .animation(.easeOut(duration: 0.12), value: model.hoveredAction)
                                    .fixedSize()
                                    .transition(.opacity.combined(with: .scale(scale: 0.68)))
                                }
                            }
                            .animation(.easeInOut(duration: 0.2), value: model.actions(on: drag))
                    case "recording":
                        WaveBars(levels: model.levels)
                        Text("Listening")
                    case "pasted":
                        Text("Pasted")
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .semibold))
                    case "pasting":
                        Text("Pasting")
                        ProcessingDots()
                    default:
                        Text("Polishing")
                        ProcessingDots()
                    }
                }
            .id(model.phase)
            .transition(.opacity)
                .font(.system(size: 12, weight: .medium))
            .foregroundColor(.white.opacity(0.88))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .offset(x: model.expanded(on: drag) ? 10 : 0)
            .animation(.easeOut(duration: 0.13), value: model.phase)
            }
            .frame(maxWidth: .infinity)

            if model.expanded(on: drag) {
                ZStack {
                    Circle().fill(Color.white.opacity(0.76))
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundColor(.black.opacity(0.76))
                }
                .frame(width: 16, height: 16)
                .overlay(ImmediateCancelTarget())
                .offset(x: -4)
                .accessibilityLabel(model.phase == "idle" ? "Hide Lill" : "Cancel dictation")
                .help(model.phase == "idle" ? "Hide until the next dictation" : "Cancel dictation without pasting")
                .transition(.identity)
            }
        }
        .padding(.horizontal, model.phase == "idle" ? 6 : 18)
        .frame(width: model.width(on: drag), height: model.pillHeight)
        .background(
            ZStack {
                if let scene {
                    // Blur a centered copy of the preview image before the capsule clips it.
                    // The inline preview never creates a behind-window effect view.
                    scene.resizable().scaledToFill()
                        .frame(width: sceneSize.width, height: sceneSize.height)
                        .clipped().blur(radius: model.style.blur, opaque: true)
                        .frame(width: model.width(on: drag), height: model.pillHeight)
                } else {
                    BackdropBlur(radius: model.style.blur)
                }
                Color(
                    red: 18.0 / 255.0,
                    green: 18.0 / 255.0,
                    blue: 18.0 / 255.0
                ).opacity(model.style.backgroundOpacity)
                LinearGradient(
                    colors: [
                        .white.opacity(model.style.glassFillOpacity * 0.55),
                        .white.opacity(model.style.glassFillOpacity),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        )
        .clipShape(Capsule())
        .overlay(
            Capsule().stroke(
                LinearGradient(
                    colors: [
                        .white.opacity(model.style.rimHighlightOpacity),
                        .white.opacity(model.style.rimHighlightOpacity * 0.16),
                        .white.opacity(model.style.rimHighlightOpacity),
                    ],
                    startPoint: UnitPoint(x: 0.5 - rimDiagonal / model.width(on: drag), y: 0.5 - rimDiagonal / model.pillHeight),
                    endPoint: UnitPoint(x: 0.5 + rimDiagonal / model.width(on: drag), y: 0.5 + rimDiagonal / model.pillHeight)
                ),
                lineWidth: 1.3
            )
        )
        .shadow(color: .black.opacity(0.34), radius: 16, y: 11)
        .contentShape(Capsule())
        .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.42), value: model.width(on: drag))
        .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.34), value: model.pillHeight)
        .offset(x: model.expanded(on: drag) ? -10 : 0)
    }
}

private struct NativeOverlayView: View {
    @ObservedObject var model: OverlayModel
    let drag: OverlayDragCoordinator

    var body: some View {
        ZStack(alignment: .bottom) {
            if lilloRibbonVisible(phase: model.phase, hasWords: !model.words.isEmpty) {
                DictationRibbon(model: model)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.identity)
            }
            LillPill(model: model, drag: drag)
                .padding(.bottom, 34)
        }
        .frame(width: panelWidth, height: panelHeight, alignment: .bottom)
        .scaleEffect(model.scale, anchor: UnitPoint(x: 0.5, y: 1 - 34 / panelHeight))
        .background(Color.clear)
    }
}

private final class NativeOverlayHostingView: NSHostingView<NativeOverlayView> {
    private let model: OverlayModel
    private let drag: OverlayDragCoordinator
    private var pointerTracking: NSTrackingArea?
    var mouseDownCount = 0
    var lastDownPosition = NSPoint.zero

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(model: OverlayModel, drag: OverlayDragCoordinator) {
        self.model = model
        self.drag = drag
        super.init(rootView: NativeOverlayView(model: model, drag: drag))
    }

    @available(*, unavailable)
    required init(rootView: NativeOverlayView) {
        fatalError("Use init(model:drag:)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    private var pillRect: NSRect {
        NSRect(
            x: bounds.midX + ((model.expanded(on: drag) ? -10 : 0) - model.width(on: drag) / 2) * model.scale,
            y: isFlipped ? bounds.height - 34 - model.pillHeight * model.scale : 34,
            width: model.width(on: drag) * model.scale,
            height: model.pillHeight * model.scale
        )
    }

    private var cancelRect: NSRect {
        NSRect(x: pillRect.minX + 14 * model.scale, y: pillRect.midY - 8 * model.scale, width: 16 * model.scale, height: 16 * model.scale)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return insidePill(local) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let tracking = NSTrackingArea(rect: .zero, options: [.activeAlways, .cursorUpdate, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited], owner: self)
        pointerTracking = tracking; addTrackingArea(tracking)
    }

    private func insidePill(_ local: NSPoint) -> Bool {
        let r = pillRect
        return NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).contains(local)
    }
    func containsPointer(_ location: NSPoint) -> Bool {
        insidePill(convert(location, from: nil))
    }
    func hitsClose(_ location: NSPoint) -> Bool {
        model.expanded(on: drag) && containsPointer(location) && cancelRect.insetBy(dx: -3, dy: -3).contains(convert(location, from: nil))
    }
    private var pressedAction: LillAction?
    func action(at location: NSPoint) -> LillAction? {
        guard containsPointer(location) else { return nil }
        let x = (convert(location, from: nil).x - bounds.midX) / model.scale
        if model.actions(on: drag) {
            if abs(x + LillHoverLayout.offset) <= LillHoverLayout.actionWidth / 2 { return .dictate }
            if abs(x - LillHoverLayout.offset) <= LillHoverLayout.actionWidth / 2 { return .meeting }
        }
        return nil
    }
    func track(_ location: NSPoint?) {
        let owner = ObjectIdentifier(drag)
        let inside = location.map(containsPointer) ?? false
        let over = (model.phase == "idle" || model.cancellable) && !model.dragging && inside
        // AppKit hitTest alone cannot forward events to another application's window.
        let capture = pressedAction != nil || drag.inProgress || inside
        if let window, window.ignoresMouseEvents == capture {
            window.ignoresMouseEvents = !capture
            if capture && !model.dragging && window.isVisible { NSCursor.pointingHand.set() }
        }
        if inside && !model.dragging { refreshCursor() }
        guard over || model.hoverOwner == owner else { return }
        if over != model.hovered || model.hoverOwner != owner {
            model.hoverOwner = over ? owner : nil
            model.hovered = over
            window?.invalidateCursorRects(for: self)
        }
        let target = over ? location.flatMap { action(at: $0) } : nil
        if target != model.hoveredAction { model.hoveredAction = target }
    }
    override func cursorUpdate(with event: NSEvent) { mouseMoved(with: event) }
    // A nonactivating panel can receive pointer events while the foreground
    // application retains the system cursor. Never activate Lillo to change it.
    private var cursorPending = false
    // Reassert the native cursor after AppKit finishes dispatching the event.
    // Never draw a second pointer or take focus from the destination app.
    private func refreshCursor() {
        guard !cursorPending, window?.isVisible == true else { return }
        cursorPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.cursorPending = false
            guard let window = self.window, window.isVisible, !window.ignoresMouseEvents,
                  !self.model.dragging, self.containsPointer(window.mouseLocationOutsideOfEventStream) else { return }
            NSCursor.pointingHand.set()
        }
    }
    override func mouseMoved(with event: NSEvent) {
        guard !model.dragging else { return }
        let point = event.locationInWindow
        track(point)
        if containsPointer(point) { NSCursor.pointingHand.set() }
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) {
        track(nil)

    }
    override func mouseDown(with event: NSEvent) {
        mouseDownCount += 1
        lastDownPosition = event.locationInWindow
        guard containsPointer(event.locationInWindow) else { return }
        pressedAction = action(at: event.locationInWindow)
        if pressedAction != nil { return }
        if hitsClose(event.locationInWindow) {
            closeLill()
            return
        }
        if event.clickCount == 2 { resetPositionCallback?(); return }
        drag.begin(at: event.locationInWindow)
        model.dragging = true
        track(nil)
        NSCursor.closedHand.set()
    }
    override func mouseDragged(with event: NSEvent) {
        guard model.dragging else { return }
        drag.move(to: event.locationInWindow)
        NSCursor.closedHand.set()
    }
    override func mouseUp(with event: NSEvent) {
        if let pressed = pressedAction {
            pressedAction = nil
            defer { track(event.locationInWindow) }
            if action(at: event.locationInWindow) == pressed { actionCallback?(pressed) }
            return
        }
        guard model.dragging else { return }
        drag.finish()
        model.dragging = false
        track(event.locationInWindow)
        window?.invalidateCursorRects(for: self)
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(pillRect, cursor: .pointingHand)
        if model.expanded(on: drag) { addCursorRect(cancelRect, cursor: .pointingHand) }
    }
}

private final class OverlayDragCoordinator {
    weak var panel: NSPanel?
    private var windowOrigin: NSPoint?
    private var pointerOrigin: NSPoint?
    var inProgress: Bool { pointerOrigin != nil }
    func begin(at location: NSPoint) {
        guard let panel else { return }
        windowOrigin = panel.frame.origin
        pointerOrigin = panel.convertPoint(toScreen: location)
    }
    func move(to location: NSPoint) {
        guard let panel, let windowOrigin, let pointerOrigin else { return }
        let pointer = panel.convertPoint(toScreen: location)
        panel.setFrameOrigin(NSPoint(x: windowOrigin.x + pointer.x - pointerOrigin.x,
                                    y: windowOrigin.y + pointer.y - pointerOrigin.y))
    }
    func finish() {
        guard let panel else { return }
        windowOrigin = nil; pointerOrigin = nil
        NSCursor.pointingHand.set()
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 1080
        let top = primaryHeight - panel.frame.maxY
        savePositionCallback?(panel.frame.minX + panelExtraX, top + panelExtraTop)
    }
}

private final class ActiveOverlayPanel: NSPanel {
    // The transparent ribbon and shadow margins may extend offscreen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    var mouseDownCount = 0
    var lastDownPosition = NSPoint.zero
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            mouseDownCount += 1; lastDownPosition = event.locationInWindow
        }
        super.sendEvent(event)
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

func appKitPointFromAccessibility(_ point: CGPoint, primaryMaxY: CGFloat) -> CGPoint {
    CGPoint(x: point.x, y: primaryMaxY - point.y)
}

struct OverlayDisplay: Equatable {
    let frame: CGRect
    let visibleFrame: CGRect
}

func appKitRectFromAccessibility(_ rect: CGRect, primaryMaxY: CGFloat) -> CGRect {
    CGRect(x: rect.minX, y: primaryMaxY - rect.maxY, width: rect.width, height: rect.height)
}

private func displayForWindow(_ window: CGRect, displays: [OverlayDisplay]) -> OverlayDisplay? {
    displays.max { lhs, rhs in
        let lhsArea = lhs.frame.intersection(window)
        let rhsArea = rhs.frame.intersection(window)
        return lhsArea.width * lhsArea.height < rhsArea.width * rhsArea.height
    }.flatMap { display in display.frame.intersects(window) ? display : nil }
}

func resolveActiveOverlayScreen(
    focusedWindow: CGRect?,
    frontmostWindow: CGRect?,
    pointer: CGPoint?,
    mainScreen: CGRect?,
    displays: [OverlayDisplay]
) -> CGRect? {
    if let focusedWindow, let display = displayForWindow(focusedWindow, displays: displays) {
        return display.visibleFrame
    }
    if let frontmostWindow, let display = displayForWindow(frontmostWindow, displays: displays) {
        return display.visibleFrame
    }
    if let pointer, let display = displays.first(where: { $0.frame.contains(pointer) }) { return display.visibleFrame }
    if let mainScreen { return mainScreen }
    return displays.first?.visibleFrame
}

private func focusedApplicationWindowFrame() -> CGRect? {
    guard let application = NSWorkspace.shared.frontmostApplication else { return nil }
    let element = AXUIElementCreateApplication(application.processIdentifier)
    var windowValue: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &windowValue) == .success,
          let windowValue, CFGetTypeID(windowValue) == AXUIElementGetTypeID() else { return nil }
    let window = unsafeBitCast(windowValue, to: AXUIElement.self)
    var positionValue: CFTypeRef?, sizeValue: CFTypeRef?
    guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
          AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
          let positionValue, let sizeValue,
          CFGetTypeID(positionValue) == AXValueGetTypeID(),
          CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
    var position = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(unsafeBitCast(positionValue, to: AXValue.self), .cgPoint, &position),
          AXValueGetValue(unsafeBitCast(sizeValue, to: AXValue.self), .cgSize, &size) else { return nil }
    return appKitRectFromAccessibility(
        CGRect(origin: position, size: size),
        primaryMaxY: NSScreen.screens.first?.frame.maxY ?? 0
    )
}

private func frontmostApplicationWindowFrame() -> CGRect? {
    guard let application = NSWorkspace.shared.frontmostApplication else { return nil }
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
    let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
    return windows.compactMap { window -> CGRect? in
        guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == application.processIdentifier,
              (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
              let bounds = window[kCGWindowBounds as String] as? [String: Any],
              let x = (bounds["X"] as? NSNumber)?.doubleValue,
              let y = (bounds["Y"] as? NSNumber)?.doubleValue,
              let width = (bounds["Width"] as? NSNumber)?.doubleValue,
              let height = (bounds["Height"] as? NSNumber)?.doubleValue else { return nil }
        let quartzFrame = CGRect(x: x, y: y, width: width, height: height)
        guard
              quartzFrame.width > 1, quartzFrame.height > 1 else { return nil }
        return appKitRectFromAccessibility(quartzFrame, primaryMaxY: primaryMaxY)
    }.max { lhs, rhs in lhs.width * lhs.height < rhs.width * rhs.height }
}

private func activeOverlayScreenFrame() -> CGRect? {
    resolveActiveOverlayScreen(
        focusedWindow: focusedApplicationWindowFrame(),
        frontmostWindow: frontmostApplicationWindowFrame(),
        pointer: NSEvent.mouseLocation,
        mainScreen: NSScreen.main?.visibleFrame,
        displays: NSScreen.screens.map { OverlayDisplay(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    )
}

func overlayNeedsVisibilityRepair(
    isVisible: Bool,
    isOnActiveSpace: Bool,
    alpha: CGFloat,
    anchor: CGPoint,
    targetScreen: CGRect?
) -> Bool {
    !isVisible || !isOnActiveSpace || alpha < 0.99 || (targetScreen.map { !$0.contains(anchor) } ?? false)
}

private final class NativeOverlayController {
    let model = OverlayModel()
    let drag = OverlayDragCoordinator()
    fileprivate var mirrors: [NSPanel] = []
    let panel: NSPanel
    var relativePosition: CGPoint?
    private var pastedHide: Timer?
    private var wordQueue: [String] = []
    private var acceptedWords: [String] = []
    private var wordWork: DispatchWorkItem?
    private var visibilityGeneration = 0
    fileprivate var active = false
    fileprivate var lastTargetScreen: CGRect?
    private var visibilityTimer: Timer?
    private let presentPanel: (NSPanel) -> Void
    private let screenFrames: () -> [CGRect]
    private let activeScreenFrame: () -> CGRect?
    var position: LilloOverlayPosition = configuredPosition
    func updatePosition(_ value: LilloOverlayPosition) {
        position = value
        if value == .none || !active { clearMirrors(); panel.orderOut(nil); panel.alphaValue = 0 }
        else { reassertActiveVisibility() }
    }
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?

    func applyVisibilityPolicy() { Self.applyPolicy(panel) }

    private static func applyPolicy(_ panel: NSPanel) {
        // Above menus, floating tools and fullscreen app content. Do not use
        // app activation or makeKeyAndOrderFront: dictation must retain focus.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        // AllSpaces alone does not make a regular app's panel eligible for
        // another application's fullscreen/Stage Manager set.
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.canHide = false
    }

    private var movementMonitors: [Any] = []
    private func updatePointer() {
        guard active, !model.dragging else { return }
        for window in [panel] + mirrors {
            guard window.isVisible, let view = window.contentView as? NativeOverlayHostingView else { continue }
            let point = window.mouseLocationOutsideOfEventStream
            if !window.ignoresMouseEvents || view.bounds.contains(point) { view.track(point) }
        }
    }
    private func observePointer() {
        guard movementMonitors.isEmpty, panel.isVisible else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] _ in self?.updatePointer() }) { movementMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] event in
            self?.updatePointer()
            return event
        }) { movementMonitors.append(local) }
    }
    private func stopObservingPointer() {
        movementMonitors.forEach { NSEvent.removeMonitor($0) }
        movementMonitors.removeAll()
    }
    private func repairActiveVisibility() {
        guard active, position != .none, !model.dragging else { return }
        let anchor = CGPoint(x: panel.frame.midX, y: panel.frame.minY + 34 + model.pillHeight / 2)
        // A Space switch can move the panel under a stationary pointer
        // without delivering mouseEntered or mouseExited.
        updatePointer()
        // Mirrored panels already cover every screen. Avoid polling other
        // apps for their focused windows while the microphone is idle.
        let target = model.phase == "idle" ? lastTargetScreen : activeScreenFrame()
        let others = screenFrames().filter { $0 != target }
        let needsRepair = target != nil && (others.count != mirrors.count ||
            zip(others, mirrors).contains { frame, window in
                !window.isVisible || !window.isOnActiveSpace || !window.occlusionState.contains(.visible)
                    || !frame.contains(CGPoint(x: window.frame.midX, y: window.frame.minY + 35))
            })
        if needsRepair || overlayNeedsVisibilityRepair(isVisible: panel.isVisible && panel.occlusionState.contains(.visible), isOnActiveSpace: panel.isOnActiveSpace,
                                        alpha: panel.alphaValue, anchor: anchor, targetScreen: target) {
            reassertActiveVisibility(targetFrame: target)
        }
    }

    private func keepActiveVisibility() {
        visibilityTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.repairActiveVisibility()
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        visibilityTimer = timer
    }

    private func clearMirrors() {
        mirrors.forEach { $0.orderOut(nil) }
        mirrors.removeAll()
    }

    func reassertActiveVisibility(targetFrame: CGRect? = nil, appearing: Bool = false) {
        guard active, position != .none else { return }
        let anchor = CGPoint(x: panel.frame.midX, y: panel.frame.minY + 34 + model.pillHeight / 2)
        let frames = screenFrames()
        if let frame = targetFrame ?? activeScreenFrame() ?? frames.first {
            lastTargetScreen = frame
            if let point = relativePosition {
                panel.setFrameOrigin(lillOrigin(point, in: frame))
            } else if !frame.contains(anchor) {
                panel.setFrameOrigin(position.origin(in: frame, panelSize: panel.frame.size))
            }
        }
        let others = frames.filter { $0 != lastTargetScreen }
        while mirrors.count > others.count { mirrors.removeLast().orderOut(nil) }
        while mirrors.count < others.count { mirrors.append(Self.makePanel(model: model)) }
        for (frame, window) in zip(others, mirrors) {
            window.setFrameOrigin(relativePosition.map { lillOrigin($0, in: frame) } ?? position.origin(in: frame, panelSize: window.frame.size))
            Self.applyPolicy(window)
            presentPanel(window)
        }
        applyVisibilityPolicy()
        presentPanel(panel)
        observePointer()
        updatePointer()
        animateAppearance(appearing: appearing)
    }

    init(
        presentPanel: @escaping (NSPanel) -> Void = { $0.orderFrontRegardless() },
        screenFrames: @escaping () -> [CGRect] = { NSScreen.screens.map(\.visibleFrame) },
        activeScreenFrame: @escaping () -> CGRect? = activeOverlayScreenFrame
    ) {
        self.presentPanel = presentPanel
        self.screenFrames = screenFrames
        self.activeScreenFrame = activeScreenFrame
        panel = Self.makePanel(model: model, drag: drag)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.reassertActiveVisibility()
            })
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let center = CGPoint(x: self.panel.frame.midX, y: self.panel.frame.minY + 34 + self.model.pillHeight / 2)
            if !NSScreen.screens.contains(where: { $0.visibleFrame.contains(center) }) { lilloNativeOverlayRecenter() }
            self.reassertActiveVisibility()
        }
    }

    private static func makePanel(model: OverlayModel, drag: OverlayDragCoordinator = OverlayDragCoordinator()) -> NSPanel {
        let panel = ActiveOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Lillo dictation"
        panel.setAccessibilityLabel("Lillo dictation")
        panel.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Cancel dictation", handler: {
                guard cancelCallback != nil else { return false }
                closeLill(); return true
            }),
            NSAccessibilityCustomAction(name: "Recenter The Lill", handler: {
                guard let resetPositionCallback else { return false }
                resetPositionCallback(); return true
            })
        ])
        drag.panel = panel
        applyPolicy(panel)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true
        panel.contentView = NativeOverlayHostingView(model: model, drag: drag)
        panel.orderOut(nil)
        return panel
    }

    deinit {
        stopObservingPointer()
        visibilityTimer?.invalidate()
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    func show(phase: String) {
        active = true
        if visibilityTimer == nil { keepActiveVisibility() }
        visibilityGeneration += 1
        pastedHide?.invalidate()
        model.hoverOwner = nil
        model.hoveredAction = nil
        model.hovered = false
        model.phase = phase
        if phase == "idle" { model.hovered = false; model.dragging = false }
        do {
            // Clear queued transcript and backdrop on every phase transition.
            wordWork?.cancel()
            wordWork = nil
            wordQueue.removeAll()
            acceptedWords.removeAll()
            model.words = []
            model.levels = Array(repeating: 0, count: 12)
        }
        if position != .none {
            let appearing = !panel.isVisible
            if appearing { panel.alphaValue = 0 }
            reassertActiveVisibility(appearing: appearing)
        } else { clearMirrors(); panel.orderOut(nil) }
        if phase == "pasted" {
            let generation = visibilityGeneration
            let work = Timer(timeInterval: 1.6, repeats: false) { [weak self] _ in
                guard let self, self.visibilityGeneration == generation else { return }
                self.show(phase: "idle")
            }
            pastedHide = work
            RunLoop.main.add(work, forMode: .common)
        }
    }

    func animateAppearance(appearing: Bool) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = appearing ? 0.28 : 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        clearMirrors()
        active = false
        panel.ignoresMouseEvents = true
        stopObservingPointer()
        visibilityTimer?.invalidate()
        visibilityTimer = nil
        visibilityGeneration += 1
        let generation = visibilityGeneration
        pastedHide?.invalidate()
        wordWork?.cancel()
        wordWork = nil
        wordQueue.removeAll()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.55
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.visibilityGeneration == generation else { return }
            self.panel.orderOut(nil)
        })
    }

    func setTopLeft(x: Double, y: Double) {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 1080
        // Preserve the existing saved pill anchor while adding transparent feather/shadow room.
        panel.setFrameOrigin(NSPoint(x: x - panelExtraX, y: primaryHeight - y + panelExtraTop - panel.frame.height))
    }

    func append(words: [String]) {
        wordQueue.append(contentsOf: words.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        wordQueue = Array(wordQueue.suffix(256))
        drainWords()
    }

    func replaceTranscript(_ words: [String]) {
        let words = Array(words.suffix(256))
        if let addition = ribbonTranscriptAddition(previous: acceptedWords, next: words) {
            acceptedWords = words
            wordQueue.append(contentsOf: addition)
            // A stalled UI must catch up to the latest preview, not spend
            // minutes replaying words that can no longer be seen.
            wordQueue = Array(wordQueue.suffix(256))
            drainWords()
        } else {
            acceptedWords = words
            wordWork?.cancel(); wordWork = nil; wordQueue = []
            model.words = words
        }
    }

    private func drainWords() {
        guard model.phase == "recording", wordWork == nil, !wordQueue.isEmpty else { return }
        let word = wordQueue.removeFirst()
        model.words.append(word)
        guard !wordQueue.isEmpty else { return }
        let delay = wordQueue.count >= 6 ? 0.09 : wordQueue.count >= 3 ? 0.145 : 0.24
        let work = DispatchWorkItem { [weak self] in
            self?.wordWork = nil
            self?.drainWords()
        }
        wordWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

// Exact overlap is intentional: recognizer revisions must replace text rather
// than silently treating a correction as appended speech.
func ribbonTranscriptAddition(previous: [String], next: [String]) -> [String]? {
    if next.starts(with: previous) { return Array(next.dropFirst(previous.count)) }
    let limit = min(previous.count, next.count)
    guard limit >= 2 else { return nil }
    for count in stride(from: limit, through: 2, by: -1) {
        if previous.suffix(count).elementsEqual(next.prefix(count)) { return Array(next.dropFirst(count)) }
    }
    return nil
}

#if DEBUG
func lilloTestBoundedRibbon(_ words: [String]) -> (lines: Int, retained: Int, last: String?, lineID: Int) {
    let model = OverlayModel()
    for word in words { model.words.append(word) }
    return (model.wrappedLines.count, model.words.count, model.words.last, model.firstLineID)
}
#endif

private var controller: NativeOverlayController?

private func closeLill() {
    guard let controller else { return }
    if controller.model.phase == "idle" || controller.model.phase == "pasted" {
        controller.hide()
    } else {
        cancelCallback?()
    }
}

// Percentages refer to the visible pill, not the invisible panel margins.
// Leave room for the expanded recording controls on either side.
func lillOrigin(_ point: CGPoint, in frame: CGRect) -> CGPoint {
    let edge = min(frame.width / 2, 135)
    return CGPoint(x: frame.minX + edge + max(0, frame.width - 2 * edge) * min(1, max(0, point.x)) - panelWidth / 2,
                   y: frame.minY + 2 + max(0, frame.height - 52) * min(1, max(0, point.y)) - 34)
}

public func lilloRelativePosition(x: Double, y: Double) -> CGPoint? {
    let origin = CGPoint(x: x - panelExtraX, y: (NSScreen.screens.first?.frame.height ?? 1080) - y + panelExtraTop - panelHeight)
    let anchor = CGPoint(x: origin.x + panelWidth / 2, y: origin.y + 34)
    guard let frame = (NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main)?.visibleFrame else { return nil }
    return CGPoint(x: min(1, max(0, (anchor.x - frame.minX - 135) / max(1, frame.width - 270))),
                   y: min(1, max(0, (anchor.y - frame.minY - 2) / max(1, frame.height - 52))))
}

public func lilloSetRelativePosition(_ point: CGPoint?) {
    onMain {
        controller?.relativePosition = point
        if point == nil { lilloNativeOverlayRecenter() }
        if controller?.active == false && controller?.model.phase == "idle" { controller?.show(phase: "idle") }
        controller?.reassertActiveVisibility()
    }
}


public func lilloNativeOverlayRecenter() {
    onMain {
        if controller == nil { controller = NativeOverlayController() }
        guard let panel = controller?.panel else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        panel.setFrameOrigin(configuredPosition.origin(in: frame, panelSize: panel.frame.size))
    }
}

func restoredOverlayOrigin(x: Double, y: Double, primaryHeight: CGFloat, screens: [CGRect], pillHeight: CGFloat = 48) -> CGPoint? {
    guard x.isFinite, y.isFinite, primaryHeight.isFinite else { return nil }
    let origin = CGPoint(x: x - panelExtraX, y: primaryHeight - y + panelExtraTop - panelHeight)
    // Validate the pill, not the transparent ribbon area above it.
    let pillCenter = CGPoint(x: origin.x + panelWidth / 2, y: origin.y + 34 + pillHeight / 2)
    guard screens.contains(where: { $0.contains(pillCenter) }) else { return nil }
    return origin
}

public func lilloNativeOverlayRestorePosition(_ x: Double, _ y: Double) -> Bool {
    guard Thread.isMainThread, let primary = NSScreen.screens.first else { return false }
    if controller == nil { controller = NativeOverlayController() }
    guard let origin = restoredOverlayOrigin(x: x, y: y, primaryHeight: primary.frame.height,
            screens: NSScreen.screens.map(\.visibleFrame), pillHeight: controller?.model.pillHeight ?? 48) else { return false }
    controller?.panel.setFrameOrigin(origin)
    return true
}

public func lilloNativeOverlaySetPositionPreference(_ value: LilloOverlayPosition) {
    onMain {
        configuredPosition = value
        guard let controller else { return }
        controller.updatePosition(value)
        lilloNativeOverlayRecenter()
    }
}

private func onMain(_ work: @escaping () -> Void) {
    if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
}

@_cdecl("lillo_native_overlay_set_callbacks")
public func lilloNativeOverlaySetCallbacks(
    _ cancel: VoidCallback?,
    _ savePosition: PositionCallback?,
    _ resetPosition: VoidCallback?
) {
    cancelCallback = cancel
    savePositionCallback = savePosition
    resetPositionCallback = resetPosition
}

public func lilloSetActions(dictate: @escaping () -> Void, meeting: @escaping () -> Void) {
    actionCallback = { action in
        switch action {
        case .dictate: dictate()
        case .meeting: meeting()
        }
    }
}

public func lilloSetMeetingActive(_ active: Bool) {
    onMain { controller?.model.meetingActive = active }
}

public func lilloNativeOverlaySetScale(_ scale: Double) {
    onMain {
        if controller == nil { controller = NativeOverlayController() }
        controller?.model.scale = scale.isFinite ? min(1, max(0.5, scale)) : 1
    }
}

@_cdecl("lillo_native_overlay_create")
public func lilloNativeOverlayCreate() {
    onMain {
        if controller == nil { controller = NativeOverlayController() }
    }
}

@_cdecl("lillo_native_overlay_show")
public func lilloNativeOverlayShow(_ phase: UnsafePointer<CChar>?) {
    let value = phase.map { String(cString: $0) } ?? "recording"
    onMain {
        if controller == nil { controller = NativeOverlayController() }
        controller?.show(phase: value)
    }
}

@_cdecl("lillo_native_overlay_hide")
public func lilloNativeOverlayHide() {
    onMain { controller?.hide() }
}

@_cdecl("lillo_native_overlay_is_visible")
public func lilloNativeOverlayIsVisible() -> Bool {
    let read = { controller.map { $0.panel.isVisible && $0.panel.alphaValue > 0.01 } ?? false }
    return Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
}

@_cdecl("lillo_native_overlay_set_position")
public func lilloNativeOverlaySetPosition(_ x: Double, _ y: Double) {
    onMain { controller?.setTopLeft(x: x, y: y) }
}

@_cdecl("lillo_native_overlay_set_style")
public func lilloNativeOverlaySetStyle(
    _ width: Double,
    _ recordingHeight: Double,
    _ processingHeight: Double,
    _ backgroundOpacity: Double,
    _ blur: Double,
    _ glassFillOpacity: Double,
    _ rimHighlightOpacity: Double
) {
    onMain {
        if controller == nil { controller = NativeOverlayController() }
        controller?.model.style = OverlayStyle(
            width: width,
            recordingHeight: recordingHeight,
            processingHeight: processingHeight,
            backgroundOpacity: backgroundOpacity,
            blur: blur,
            glassFillOpacity: glassFillOpacity,
            rimHighlightOpacity: rimHighlightOpacity
        )
    }
}

@_cdecl("lillo_native_overlay_set_levels")
public func lilloNativeOverlaySetLevels(_ values: UnsafePointer<Double>?, _ count: Int32) {
    guard let values, count > 0 else { return }
    let copied = Array(UnsafeBufferPointer(start: values, count: Int(count))).prefix(12)
    onMain { controller?.model.levels = Array(copied) }
}

@_cdecl("lillo_native_overlay_append_words")
public func lilloNativeOverlayAppendWords(_ json: UnsafePointer<CChar>?) {
    guard let json else { return }
    let value = String(cString: json)
    guard let data = value.data(using: .utf8),
          let words = try? JSONDecoder().decode([String].self, from: data) else { return }
    onMain { controller?.append(words: words) }
}

public func lilloNativeOverlaySetTranscript(_ text: String) {
    onMain {
        guard let controller, controller.model.phase == "recording" else { return }
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        controller.replaceTranscript(words)
    }
}

#if DEBUG
func lilloTestHiddenPositionDoesNotPresentOrCancel() -> Bool {
    let overlay = NativeOverlayController()
    overlay.position = .none
    for phase in ["recording", "processing", "pasted"] {
        overlay.show(phase: phase)
        overlay.reassertActiveVisibility()
        if overlay.panel.isVisible || overlay.model.phase != phase { return false }
    }
    overlay.hide()
    return !overlay.panel.isVisible
}

func lilloTestOverlayAccessibleActions() -> Bool {
    let overlay = NativeOverlayController()
    return overlay.panel.title == "Lillo dictation"
        && overlay.panel.accessibilityLabel() == "Lillo dictation"
        && overlay.panel.accessibilityCustomActions()?.map(\.name) == ["Cancel dictation", "Recenter The Lill"]
        && !overlay.panel.canBecomeKey && !overlay.panel.isVisible
}

func lilloTestEventDrivenDrag() -> Bool {
    let overlay = NativeOverlayController()
    let origin = overlay.panel.frame.origin
    overlay.drag.begin(at: NSPoint(x: 200, y: 60))
    overlay.drag.move(to: NSPoint(x: 260, y: 85))
    let moved = overlay.panel.frame.origin
    // After the window follows the pointer, the same screen point has the
    // original local offset. Repeated input must not accumulate extra movement.
    for _ in 0..<20 { overlay.drag.move(to: NSPoint(x: 200, y: 60)) }
    let stable = overlay.panel.frame.origin == moved
    overlay.drag.finish()
    overlay.drag.move(to: NSPoint(x: 300, y: 100))
    return moved == NSPoint(x: origin.x + 60, y: origin.y + 25)
        && stable && overlay.panel.frame.origin == moved && !overlay.panel.isVisible
}

public func lilloNativeOverlayDiagnostics() -> [String: Double] {
    guard Thread.isMainThread, let controller else { return [:] }
    let view = controller.panel.contentView as? NativeOverlayHostingView
    let panel = controller.panel as? ActiveOverlayPanel
    return ["idle": controller.model.phase == "idle" ? 1 : 0, "scale": controller.model.scale,
            "visible": controller.panel.isVisible ? 1 : 0,
            "mic_hovered": controller.model.hoveredAction == .dictate ? 1 : 0,
            "meeting_hovered": controller.model.hoveredAction == .meeting ? 1 : 0,
            "click_through": controller.panel.ignoresMouseEvents ? 1 : 0,
            "active": controller.active ? 1 : 0,
            "alpha": controller.panel.alphaValue,
            "joins_all_applications": controller.panel.collectionBehavior.contains(.canJoinAllApplications) ? 1 : 0,
            "window_level": Double(controller.panel.level.rawValue),
            "on_active_space": controller.panel.isOnActiveSpace ? 1 : 0,
            "x": controller.panel.frame.minX, "y": controller.panel.frame.minY,
            "target_screen_x": controller.lastTargetScreen.map { Double($0.minX) } ?? .nan,
            "target_screen_y": controller.lastTargetScreen.map { Double($0.minY) } ?? .nan,
            "mouse_down_count": Double(view?.mouseDownCount ?? 0),
            "panel_mouse_down_count": Double(panel?.mouseDownCount ?? 0),
            "panel_last_down_x": Double(panel?.lastDownPosition.x ?? 0),
            "panel_last_down_y": Double(panel?.lastDownPosition.y ?? 0),
            "content_flipped": view?.isFlipped == true ? 1 : 0,
            "last_down_x": Double(view?.lastDownPosition.x ?? 0),
            "last_down_y": Double(view?.lastDownPosition.y ?? 0),
            "hovered": controller.model.hovered ? 1 : 0,
            "dragging": controller.model.dragging ? 1 : 0]
}

func lilloTestRestoresInterruptedFade() -> Bool {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let overlay = NativeOverlayController()
    // Exercise the same already-visible branch used when show interrupts hide,
    // but never order the test panel onto the user's screen.
    overlay.panel.alphaValue = 0.2
    overlay.animateAppearance(appearing: false)
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    return overlay.panel.alphaValue > 0.99 && !overlay.panel.isVisible
}

func lilloTestAlwaysOnTopPolicy() -> Bool {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let overlay = NativeOverlayController()
    overlay.panel.level = .normal
    overlay.applyVisibilityPolicy()
    let policy = overlay.panel.level.rawValue > NSWindow.Level.screenSaver.rawValue
        && overlay.panel.collectionBehavior.contains(.canJoinAllSpaces)
        && overlay.panel.collectionBehavior.contains(.fullScreenAuxiliary)
        && overlay.panel.collectionBehavior.contains(.canJoinAllApplications)
        && !overlay.panel.canBecomeKey && !overlay.panel.canBecomeMain
        && !overlay.panel.hidesOnDeactivate && !overlay.panel.canHide
        && overlay.panel.contentView?.acceptsFirstMouse(for: nil) == true
    // Workspace changes while idle must never resurrect a dismissed Lill.
    overlay.reassertActiveVisibility()
    return policy && !overlay.panel.isVisible
}

func lilloTestImmediateCancel() -> Bool {
    let target = CancelHitView()
    var calls = 0
    target.cancel = { calls += 1 }
    guard let event = NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ) else { return false }
    target.mouseDown(with: event)
    return calls == 1 && target.acceptsFirstMouse(for: event)
}

func lilloTestRapidReopen() -> Bool {
    let overlay = NativeOverlayController()
    overlay.show(phase: "recording")
    overlay.hide()
    overlay.show(phase: "recording")
    RunLoop.main.run(until: Date().addingTimeInterval(0.7))
    let visible = overlay.panel.isVisible
    overlay.panel.orderOut(nil)
    return visible
}

func lilloNativeOverlaySetHovered(_ hovered: Bool) {
    onMain { controller?.model.hovered = hovered }
}
#endif


#if DEBUG
// Exercise the real lifecycle with presentation intercepted: no test windows.
func lilloTestActiveVisibilityRecovery() -> Bool {
    var presentations = 0
    let overlay = NativeOverlayController(presentPanel: { _ in presentations += 1 })
    overlay.position = .bottom
    for cycle in 0..<20 {
        overlay.show(phase: cycle.isMultiple(of: 2) ? "recording" : "processing")
        let initial = presentations
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        guard presentations > initial else { overlay.hide(); return false }
        overlay.hide()
    }
    let stopped = presentations
    RunLoop.main.run(until: Date().addingTimeInterval(0.7))
    guard presentations == stopped else { return false }
    overlay.position = .none
    overlay.show(phase: "recording")
    RunLoop.main.run(until: Date().addingTimeInterval(0.7))
    overlay.hide()
    return presentations == stopped && !overlay.panel.isVisible
}

@MainActor
func lilloTestPillHoverAndPlacement() -> Bool {
    let screen = CGRect(x: 0, y: 66, width: 1920, height: 984)
    let overlay = NativeOverlayController(presentPanel: { _ in }, screenFrames: { [screen] }, activeScreenFrame: { screen })
    defer { overlay.hide() }
    overlay.position = .bottom
    overlay.panel.setFrameOrigin(overlay.position.origin(in: screen, panelSize: overlay.panel.frame.size))
    guard let view = overlay.panel.contentView as? NativeOverlayHostingView else { return false }
    let middle = panelWidth / 2
    for scale in [0.5, 0.75, 0.9, 0.92, 1.0] {
        overlay.model.scale = scale
        for phase in ["idle", "recording", "pasted", "processing"] {
            overlay.show(phase: phase)
            let inside = CGPoint(x: middle, y: 34 + overlay.model.pillHeight * scale / 2)
            let outside = CGPoint(x: middle, y: 33)
            let corner = CGPoint(x: middle - (overlay.model.pillWidth / 2 - 1) * scale, y: 34 + scale)
            view.track(outside)
            guard overlay.panel.ignoresMouseEvents, !overlay.model.expanded, !view.containsPointer(corner), !view.containsPointer(outside) else { return false }
            view.track(inside)
            guard !overlay.panel.ignoresMouseEvents, view.containsPointer(inside), overlay.model.expanded == overlay.model.cancellable else { return false }
            let close = CGPoint(x: middle - (overlay.model.pillWidth / 2 - 12) * scale, y: inside.y)
            guard view.hitsClose(close) == overlay.model.cancellable else { return false }
            func capture(_ suffix: String) {
                guard scale == 0.9, let folder = ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"] else { return }
                let host = NSHostingView(rootView: NativeOverlayView(model: overlay.model, drag: overlay.drag))
                host.frame = NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight)
                host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                let url = URL(fileURLWithPath: folder).appendingPathComponent("lill-\(phase)-\(suffix).png")
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
            }
            let mic = CGPoint(x: middle - 34 * scale, y: inside.y)
            let meeting = CGPoint(x: middle + 34 * scale, y: inside.y)
            if phase == "idle" {
                guard overlay.model.width(on: overlay.drag) == 104,
                      view.action(at: CGPoint(x: middle - 15 * scale, y: inside.y)) == nil,
                      view.action(at: CGPoint(x: middle + 15 * scale, y: inside.y)) == nil,
                      view.action(at: mic) == .dictate, view.action(at: meeting) == .meeting,
                      view.action(at: inside) == nil, !overlay.model.expanded else { return false }
                view.track(mic)
                guard view.action(at: mic) == .dictate, overlay.model.hoveredAction == .dictate else { return false }
                capture("mic")
                view.track(meeting)
                guard overlay.model.hoveredAction == .meeting else { return false }
                capture("people")
                view.track(inside)
                guard overlay.model.hoveredAction == nil else { return false }
                overlay.model.meetingActive = true
                capture("meeting")
                overlay.model.meetingActive = false
            } else if overlay.model.cancellable {
                guard view.action(at: CGPoint(x: middle + 30 * scale, y: inside.y)) == nil else { return false }
            }
            capture("hover")
            view.track(outside)
            guard overlay.model.hoveredAction == nil, !overlay.model.expanded, !view.hitsClose(close) else { return false }
            guard view.action(at: mic) == nil, view.action(at: meeting) == nil else { return false }
            capture("exit")
            view.track(inside)
            view.track(nil)
            guard !overlay.model.expanded else { return false }
        }
    }
    let oldCenter = screen.minY + 34 + (12 + (panelHeight - 34 - 24) / 2) * 0.92
    let newCenter = overlay.panel.frame.minY + 34 + 14 * 0.92
    return abs(oldCenter - newCenter - 40) < 6
}

func lilloTestOverlayFollowsActiveScreen() -> Bool {
    let left = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let right = CGRect(x: 1440, y: 0, width: 1440, height: 900)
    var active = left
    let overlay = NativeOverlayController(
        presentPanel: { _ in },
        screenFrames: { [left, right] },
        activeScreenFrame: { active }
    )
    overlay.position = .bottom
    overlay.panel.setFrameOrigin(overlay.position.origin(in: left, panelSize: overlay.panel.frame.size))
    overlay.model.scale = 0.6
    overlay.show(phase: "idle")
    guard overlay.panel.ignoresMouseEvents, !overlay.model.expanded,
          overlay.mirrors.first?.ignoresMouseEvents == true else { return false }
    guard let view = overlay.panel.contentView as? NativeOverlayHostingView else { return false }
    let center = CGPoint(x: panelWidth / 2, y: 34 + 8 * overlay.model.scale)
    view.track(center)
    guard !overlay.panel.ignoresMouseEvents else { return false }
    view.track(CGPoint(x: center.x + 90, y: center.y))
    guard overlay.panel.ignoresMouseEvents else { return false }
    view.track(center)
    guard view.containsPointer(center), !view.hitsClose(center), !overlay.model.expanded,
          overlay.model.pillWidth == 54, overlay.model.pillHeight == 28 else { return false }
    view.track(nil)
    overlay.relativePosition = CGPoint(x: 0.5, y: 0)
    overlay.show(phase: "recording")
    guard abs(overlay.panel.frame.minY + 34 - left.minY - 2) < 1 else { return false }
    guard overlay.panel.ignoresMouseEvents else { return false }
    for index in 0..<20 {
        active = index.isMultiple(of: 2) ? right : left
        overlay.reassertActiveVisibility()
        let pillCenter = CGPoint(
            x: overlay.panel.frame.midX,
            y: overlay.panel.frame.minY + 34 + overlay.model.pillHeight / 2
        )
        guard active.contains(pillCenter), overlay.mirrors.count == 1,
              let other = overlay.mirrors.first, !other.canBecomeKey,
              (active == left ? right : left).contains(CGPoint(x: other.frame.midX, y: other.frame.midY))
        else { overlay.hide(); return false }
    }
    overlay.show(phase: "pasted")
    RunLoop.main.run(until: Date().addingTimeInterval(1.8))
    guard overlay.active, overlay.model.phase == "idle", overlay.panel.ignoresMouseEvents,
          overlay.mirrors.count == 1 else { return false }
    overlay.hide()
    return overlay.mirrors.isEmpty && !overlay.panel.isVisible
}
#endif
