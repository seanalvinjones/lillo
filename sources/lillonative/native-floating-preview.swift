import AppKit
import SwiftUI
import LilloOverlay

@MainActor final class NativeFloatingPreview: ObservableObject {
    @Published private(set) var visible = false
    @Published private(set) var blocked = false
    @Published var phase = "recording"
    private var panel: NSPanel?
    func toggle(appearance: NativeAppearance) {
        if visible { close(); return }
        guard NativeRecordingModel.shared.phase == .idle, !NativeRecordingModel.shared.isStarting else { blocked = true; return }
        blocked = false
        let panel = NativePreviewPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 72), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.level = .statusBar; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = false
        panel.contentView = NSHostingView(rootView: FloatingContent(owner: self, appearance: appearance))
        let pointer = NSEvent.mouseLocation
        if let frame = (NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main)?.visibleFrame {
            panel.setFrameOrigin(Self.origin(pointer: pointer, screen: frame, size: panel.frame.size))
        }
        self.panel = panel; visible = true; panel.orderFrontRegardless()
    }
    static func origin(pointer: CGPoint, screen: CGRect, size: CGSize) -> CGPoint {
        let x = min(max(pointer.x - size.width / 2, screen.minX), screen.maxX - size.width)
        let above = pointer.y + 35
        let y = above + size.height <= screen.maxY ? above : pointer.y - size.height - 35
        return CGPoint(x: x, y: max(screen.minY, y))
    }
    func close() { blocked = false; panel?.orderOut(nil); panel?.close(); panel = nil; visible = false }
    private struct FloatingContent: View {
        @ObservedObject var owner: NativeFloatingPreview
        @ObservedObject var appearance: NativeAppearance
        @ObservedObject private var recording = NativeRecordingModel.shared
        var body: some View {
            ZStack {
                NativePreviewDragSurface()
                LilloAppearancePreview(phase: owner.phase, width: appearance.lillValue(.width),
                    recordingHeight: appearance.lillValue(.recordingHeight), processingHeight: appearance.lillValue(.processingHeight),
                    backgroundOpacity: appearance.lillOpacity / 100, blur: appearance.lillValue(.blur),
                    glassFillOpacity: appearance.lillValue(.glassFill), rimHighlightOpacity: appearance.lillValue(.rimHighlight))
                    .scaleEffect(appearance.lillScale / 100).allowsHitTesting(false)
                Button { owner.close() } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(.white, .black.opacity(0.75)) }
                    .buttonStyle(NativePlainButtonStyle()).offset(x: -110).accessibilityLabel("Close floating preview")
            }.frame(width: 260, height: 72)
                .onChange(of: recording.phase) { _, phase in if phase != .idle { owner.close() } }
        }
    }
}

/// A preview must never activate the settings window or leave the current Space.
final class NativePreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct NativePreviewDragSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> NativePreviewDragView { NativePreviewDragView() }
    func updateNSView(_ view: NativePreviewDragView, context: Context) {}
}

/// Uses screen deltas derived from each event, so the moving window cannot
/// repeatedly add its own displacement. No global input monitors or cursor stack.
final class NativePreviewDragView: NSView {
    private var start: (pointer: NSPoint, origin: NSPoint)?
    var cursorUpdates = true
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        start = (window.convertPoint(toScreen: event.locationInWindow), window.frame.origin)
        if cursorUpdates { NSCursor.closedHand.set() }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        window.setFrameOrigin(NSPoint(x: start.origin.x + point.x - start.pointer.x,
                                      y: start.origin.y + point.y - start.pointer.y))
    }
    override func mouseUp(with event: NSEvent) {
        start = nil
        if cursorUpdates { NSCursor.openHand.set() }
    }
}
