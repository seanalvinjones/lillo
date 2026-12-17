import AppKit
import SwiftUI

public typealias VoidCallback = @convention(c) () -> Void
public typealias PositionCallback = @convention(c) (Double, Double) -> Void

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
                y: self == .top ? frame.maxY - panelSize.height - 8 : frame.minY + 8)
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
    @Published var levels = Array(repeating: 0.0, count: 12)
    @Published var words: [String] = [] {
        didSet { if !pruning { updateLines(previous: oldValue) } }
    }
    private var pruning = false
    private(set) var wrappedLines: [[String]] = [[]]
    private(set) var firstLineID = 0
    @Published var style = OverlayStyle()
    @Published var hovered = false
    @Published var dragging = false

    var expanded: Bool { hovered || dragging }

    var pillWidth: Double {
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
        phase == "recording" ? style.recordingHeight : style.processingHeight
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
    public init(phase: String, width: Double, recordingHeight: Double, processingHeight: Double,
                backgroundOpacity: Double, blur: Double, glassFillOpacity: Double, rimHighlightOpacity: Double) {
        let model = OverlayModel()
        model.phase = phase
        model.levels = [0.1, 0.35, 0.65, 0.25, 0.8, 0.5, 0.2, 0.6, 0.3, 0.15, 0.4, 0.2]
        model.style = OverlayStyle(width: width, recordingHeight: recordingHeight, processingHeight: processingHeight,
            backgroundOpacity: backgroundOpacity, blur: blur, glassFillOpacity: glassFillOpacity, rimHighlightOpacity: rimHighlightOpacity)
        self.model = model
    }
    public var body: some View {
        LillPill(model: model, drag: drag, interactive: false)
            .allowsHitTesting(false).padding(.vertical, 26).padding(.horizontal, 32)
            .accessibilityLabel("The Lill Appearance Preview")
    }
}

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
    var cancel: () -> Void = { cancelCallback?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { cancel() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

private struct ImmediateCancelTarget: NSViewRepresentable {
    func makeNSView(context: Context) -> CancelHitView { CancelHitView() }
    func updateNSView(_ view: CancelHitView, context: Context) {}
}

private struct LillPill: View {
    @ObservedObject var model: OverlayModel
    let drag: OverlayDragCoordinator
    var interactive = true

    var body: some View {
        // Keep the rim at 45° in screen space, regardless of the pill's aspect ratio.
        let rimDiagonal = (model.pillWidth + model.pillHeight) / 4
        ZStack(alignment: .leading) {
            HStack(spacing: 10) {
                Group {
                    switch model.phase {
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
            .offset(x: model.contentOffset)
            .animation(.easeOut(duration: 0.13), value: model.phase)
            }
            .frame(maxWidth: .infinity)

            if model.expanded {
                ZStack {
                    Circle().fill(Color.white.opacity(0.76))
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundColor(.black.opacity(0.76))
                }
                .frame(width: 16, height: 16)
                .overlay(ImmediateCancelTarget())
                .offset(x: -4)
                .accessibilityLabel("Cancel dictation")
                .help("Cancel dictation without pasting")
                .transition(.opacity.combined(with: .scale(scale: 0.84)))
            }
        }
        .padding(.horizontal, 18)
        .frame(width: model.pillWidth, height: model.pillHeight)
        .background(
            ZStack {
                BackdropBlur(radius: model.style.blur)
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
                    startPoint: UnitPoint(x: 0.5 - rimDiagonal / model.pillWidth, y: 0.5 - rimDiagonal / model.pillHeight),
                    endPoint: UnitPoint(x: 0.5 + rimDiagonal / model.pillWidth, y: 0.5 + rimDiagonal / model.pillHeight)
                ),
                lineWidth: 1.3
            )
        )
        .shadow(color: .black.opacity(0.34), radius: 16, y: 11)
        .contentShape(Capsule())
        .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.42), value: model.pillWidth)
        .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.34), value: model.pillHeight)
        .offset(x: model.pillOffset)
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
        .frame(width: panelWidth, height: panelHeight)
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
            x: (bounds.width - model.pillWidth) / 2 + model.pillOffset,
            y: isFlipped ? bounds.height - 34 - model.pillHeight : 34,
            width: model.pillWidth,
            height: model.pillHeight
        )
    }

    private var cancelRect: NSRect {
        NSRect(x: pillRect.minX + 14, y: pillRect.midY - 8, width: 16, height: 16)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if pillRect.contains(local), !(model.expanded && cancelRect.contains(local)) { return self }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let tracking = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited], owner: self)
        pointerTracking = tracking; addTrackingArea(tracking)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !model.dragging else { return }
        let local = convert(event.locationInWindow, from: nil)
        let hovered = pillRect.contains(local)
        if model.hovered != hovered {
            withAnimation(.easeOut(duration: 0.2)) { model.hovered = hovered }
            window?.invalidateCursorRects(for: self)
        }
        (hovered && !cancelRect.contains(local) ? NSCursor.openHand : NSCursor.arrow).set()
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) {
        guard !model.dragging else { return }
        withAnimation(.easeOut(duration: 0.2)) { model.hovered = false }
        NSCursor.arrow.set()
    }
    override func mouseDown(with event: NSEvent) {
        mouseDownCount += 1
        lastDownPosition = event.locationInWindow
        guard pillRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        if event.clickCount == 2 { resetPositionCallback?(); return }
        model.dragging = true
        NSCursor.closedHand.set()
        drag.begin(at: event.locationInWindow)
    }
    override func mouseDragged(with event: NSEvent) {
        guard model.dragging else { return }
        drag.move(to: event.locationInWindow)
        NSCursor.closedHand.set()
    }
    override func mouseUp(with event: NSEvent) {
        guard model.dragging else { return }
        drag.finish()
        model.dragging = false
        window?.invalidateCursorRects(for: self)
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(pillRect, cursor: .openHand)
        if model.expanded { addCursorRect(cancelRect, cursor: .arrow) }
    }
}

private final class OverlayDragCoordinator {
    weak var panel: NSPanel?
    private var windowOrigin: NSPoint?
    private var pointerOrigin: NSPoint?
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
        NSCursor.openHand.set()
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 1080
        let top = primaryHeight - panel.frame.maxY
        savePositionCallback?(panel.frame.minX + panelExtraX, top + panelExtraTop)
    }
}

private final class ActiveOverlayPanel: NSPanel {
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
          let windowValue else { return nil }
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
    let panel: NSPanel
    private var pastedHide: DispatchWorkItem?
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
        visibilityGeneration += 1
        if value == .none || !active { panel.orderOut(nil); panel.alphaValue = 0 }
        else { reassertActiveVisibility() }
    }
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?

    func applyVisibilityPolicy() {
        // Above menus, floating tools and fullscreen app content. Do not use
        // app activation or makeKeyAndOrderFront: dictation must retain focus.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        // AllSpaces alone does not make a regular app's panel eligible for
        // another application's fullscreen/Stage Manager set.
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
    }

    private func repairActiveVisibility() {
        guard active, position != .none, !model.dragging else { return }
        let anchor = CGPoint(x: panel.frame.midX, y: panel.frame.minY + 34 + model.pillHeight / 2)
        let target = activeScreenFrame()
        if overlayNeedsVisibilityRepair(isVisible: panel.isVisible, isOnActiveSpace: panel.isOnActiveSpace,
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

    func reassertActiveVisibility(targetFrame: CGRect? = nil) {
        guard active, position != .none else { return }
        let anchor = CGPoint(x: panel.frame.midX, y: panel.frame.minY + 34 + model.pillHeight / 2)
        let frames = screenFrames()
        if let frame = targetFrame ?? activeScreenFrame() {
            lastTargetScreen = frame
            if !frame.contains(anchor) {
                panel.setFrameOrigin(position.origin(in: frame, panelSize: panel.frame.size))
            }
        } else if !frames.contains(where: { $0.contains(anchor) }), let frame = frames.first {
            lastTargetScreen = frame
            panel.setFrameOrigin(position.origin(in: frame, panelSize: panel.frame.size))
        }
        applyVisibilityPolicy()
        presentPanel(panel)
        animateAppearance(appearing: false)
    }

    init(
        presentPanel: @escaping (NSPanel) -> Void = { $0.orderFrontRegardless() },
        screenFrames: @escaping () -> [CGRect] = { NSScreen.screens.map(\.visibleFrame) },
        activeScreenFrame: @escaping () -> CGRect? = activeOverlayScreenFrame
    ) {
        self.presentPanel = presentPanel
        self.screenFrames = screenFrames
        self.activeScreenFrame = activeScreenFrame
        panel = ActiveOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Lillo dictation"
        panel.setAccessibilityLabel("Lillo dictation")
        panel.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Cancel dictation", handler: {
                guard let cancelCallback else { return false }
                cancelCallback(); return true
            }),
            NSAccessibilityCustomAction(name: "Recenter The Lill", handler: {
                guard let resetPositionCallback else { return false }
                resetPositionCallback(); return true
            })
        ])
        drag.panel = panel
        applyVisibilityPolicy()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.contentView = NativeOverlayHostingView(model: model, drag: drag)
        panel.orderOut(nil)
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

    deinit {
        visibilityTimer?.invalidate()
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    func show(phase: String) {
        active = true
        keepActiveVisibility()
        visibilityGeneration += 1
        pastedHide?.cancel()
        model.phase = phase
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
            applyVisibilityPolicy()
            presentPanel(panel)
            animateAppearance(appearing: appearing)
        } else { panel.orderOut(nil) }
        if phase == "pasted" {
            let generation = visibilityGeneration
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.visibilityGeneration == generation else { return }
                self.hide()
            }
            pastedHide = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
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
        active = false
        visibilityTimer?.invalidate()
        visibilityTimer = nil
        visibilityGeneration += 1
        let generation = visibilityGeneration
        pastedHide?.cancel()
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

private var controller: NativeOverlayController?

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
public func lilloNativeOverlayDiagnostics() -> [String: Double] {
    guard Thread.isMainThread, let controller else { return [:] }
    let view = controller.panel.contentView as? NativeOverlayHostingView
    let panel = controller.panel as? ActiveOverlayPanel
    return ["visible": controller.panel.isVisible ? 1 : 0,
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
#endif
