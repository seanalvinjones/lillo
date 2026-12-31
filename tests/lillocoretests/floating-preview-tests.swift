import AppKit
import Testing
@testable import LilloNative

@MainActor struct FloatingPreviewTests {
    @Test func floatingPreviewStaysNearPointerAndInsideSelectedScreen() {
        let screen = CGRect(x: -1440, y: 50, width: 1440, height: 850)
        let size = CGSize(width: 260, height: 72)
        for pointer in [CGPoint(x: -1438, y: 55), CGPoint(x: -2, y: 899), CGPoint(x: -540, y: 500)] {
            let frame = CGRect(origin: NativeFloatingPreview.origin(pointer: pointer, screen: screen, size: size), size: size)
            #expect(screen.contains(frame))
            #expect(!frame.contains(pointer))
        }
    }

    @Test func twentyPreviewDragsUseStableEventCoordinatesWithoutShowingOrActivating() throws {
        let panel = NativePreviewPanel(contentRect: NSRect(x: 100, y: 100, width: 320, height: 140), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let view = NativePreviewDragView(frame: NSRect(x: 0, y: 0, width: 320, height: 140))
        view.cursorUpdates = false // No real pointer changes in fixture tests.
        panel.contentView = view
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        for _ in 0..<20 {
            let origin = panel.frame.origin
            view.mouseDown(with: try event(.leftMouseDown, NSPoint(x: 100, y: 70)))
            view.mouseDragged(with: try event(.leftMouseDragged, NSPoint(x: 140, y: 90)))
            let expected = NSPoint(x: origin.x + 40, y: origin.y + 20)
            #expect(panel.frame.origin == expected)
            for _ in 0..<20 { view.mouseDragged(with: try event(.leftMouseDragged, NSPoint(x: 100, y: 70))) }
            #expect(panel.frame.origin == expected)
            view.mouseUp(with: try event(.leftMouseUp, NSPoint(x: 100, y: 70)))
            view.mouseDragged(with: try event(.leftMouseDragged, NSPoint(x: 200, y: 70)))
            #expect(panel.frame.origin == expected)
        }
        #expect(!panel.isVisible && !panel.isKeyWindow && !panel.canBecomeKey && !panel.canBecomeMain)
        #expect(view.acceptsFirstMouse(for: nil))
    }
}
