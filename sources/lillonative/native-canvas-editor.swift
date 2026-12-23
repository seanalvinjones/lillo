import SwiftUI
import AppKit

/// A native, undo-capable canvas field with no scrollbar gutter or boxed border.
struct NativeCanvasEditor: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat = 13
    var isDictationPractice = false
    var onEditingChanged: (Bool) -> Void = { _ in }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false; scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        if isDictationPractice { editor.identifier = NSUserInterfaceItemIdentifier("lillo-dictation-practice") }
        editor.isRichText = false; editor.allowsUndo = true
        editor.isEditable = true; editor.isSelectable = true
        editor.drawsBackground = false
        editor.font = NativeTypography.paragraph(fontSize)
        editor.textColor = NSColor(name: nil) { appearance in
            NSColor(NativePalette.text(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light))
        }
        editor.textContainerInset = NSSize(width: 0, height: 6)
        editor.textContainer?.lineFragmentPadding = 0
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = context.coordinator
        editor.string = text
        if isDictationPractice { editor.alignment = .center }
        scroll.documentView = editor
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.owner = self
        guard let editor = scroll.documentView as? NSTextView else { return }
        if editor.string != text {
            let selection = editor.selectedRange()
            editor.string = text
            let length = (text as NSString).length
            editor.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
        }
    }
    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: NativeCanvasEditor
        init(_ owner: NativeCanvasEditor) { self.owner = owner }
        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            owner.text = editor.string
        }
        func textDidBeginEditing(_ notification: Notification) { owner.onEditingChanged(true) }
        func textDidEndEditing(_ notification: Notification) { owner.onEditingChanged(false) }
    }
}
