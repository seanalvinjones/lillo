import SwiftUI
import AppKit

/// Captures only keys in this focused control while the global dictation tap is suspended.
struct NativeShortcutRecorder: NSViewRepresentable {
    var finish: (String?) -> Void
    func makeNSView(context: Context) -> CaptureView { CaptureView(finish: finish) }
    func updateNSView(_ view: CaptureView, context: Context) { view.finish = finish }
    final class CaptureView: NSView {
        var finish: (String?) -> Void
        private var heldModifiers: [String] = []
        init(finish: @escaping (String?) -> Void) { self.finish = finish; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); window?.makeFirstResponder(self) }
        private func modifiers(_ flags: NSEvent.ModifierFlags) -> [String] {
            var names: [String] = []
            if flags.contains(.control) { names.append("control") }
            if flags.contains(.option) { names.append("option") }
            if flags.contains(.shift) { names.append("shift") }
            if flags.contains(.command) { names.append("command") }
            if flags.contains(.function) { names.append("fn") }
            return names
        }
        override func flagsChanged(with event: NSEvent) {
            let names = modifiers(event.modifierFlags)
            if names.isEmpty, !heldModifiers.isEmpty { let value = heldModifiers.joined(separator: "+"); heldModifiers = []; finish(value) }
            else if names.count >= heldModifiers.count { heldModifiers = names }
        }
        override func keyDown(with event: NSEvent) {
            guard !event.isARepeat else { return }
            if event.keyCode == 53 { heldModifiers = []; finish(nil); return }
            let special: [UInt16: String] = [49:"space",36:"return",48:"tab",51:"delete",115:"home",119:"end",117:"forwarddelete",123:"left",124:"right",125:"down",126:"up",116:"pageup",121:"pagedown"]
            guard let key = special[event.keyCode] ?? event.charactersIgnoringModifiers?.lowercased(), !key.isEmpty else { return }
            heldModifiers = []
            finish((modifiers(event.modifierFlags) + [key]).joined(separator: "+"))
        }
        override func cancelOperation(_ sender: Any?) { finish(nil) }
    }
}
