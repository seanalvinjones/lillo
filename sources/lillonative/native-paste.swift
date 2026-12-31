import AppKit
import ApplicationServices

@MainActor
enum NativePaste {
    struct TextContext: Sendable, Equatable {
        var before: String
        var after: String
    }
    struct Runtime {
        var trusted: () -> Bool
        var frontmost: () -> (pid: Int32, bundle: String)?
        var ownPID: Int32
        var clipboard: (String, Bool) -> Bool
        var send: (String, NativeOutputSettings.Method, Int32) -> Bool
        var cancelSubmit: () -> Void
        var enqueue: (NativeOutputSettings.Submit, Int32) -> Void
        var practice: (String) -> Bool = { _ in false }
        var context: (Int32) -> TextContext? = { _ in nil }
    }
    private static let clipboard = NativeClipboardTransfer()
    private static let autoSubmit = NativeAutoSubmit.live
    static func cancelPendingSubmit() { autoSubmit.cancel() }
    // Metadata only; submitted means macOS received events, not destination acceptance.
    private(set) static var lastAttempt: [String: String] = [:]
    private static var landing: NativePasteLanding?
    /// Returns once the last paste is visible in its app, or after a short limit.
    static func waitForLanding() async throws {
        guard let watched = landing else { return }
        landing = nil
        // Accessibility calls can block on a busy app, so they stay off the main thread.
        let wait = Task.detached(priority: .userInitiated) { try await watched.wait() }
        let landed = try await withTaskCancellationHandler { try await wait.value } onCancel: { wait.cancel() }
        lastAttempt["landed"] = landed ? "seen" : "unconfirmed"
    }
    static func submit(_ text: String) -> Bool {
        landing = nil
        lastAttempt = perform(text, settings: .shared, runtime: Runtime(
            trusted: { AXIsProcessTrusted() }, frontmost: {
                NSWorkspace.shared.frontmostApplication.map { ($0.processIdentifier, $0.bundleIdentifier ?? "unknown") }
            }, ownPID: ProcessInfo.processInfo.processIdentifier,
            clipboard: { clipboard.prepare($0, keep: $1) }, send: { text, method, pid in
                landing = .watch(pid)
                return send(text, method: method, pid: pid)
            },
            cancelSubmit: { autoSubmit.cancel() }, enqueue: { autoSubmit.enqueue($0, destination: $1) },
            practice: { insertPractice($0, responder: NSApp.keyWindow?.firstResponder) },
            context: focusedTextContext))
        return lastAttempt["result"] == "submitted"
    }
    static func perform(_ text: String, settings: NativeOutputSettings, runtime: Runtime) -> [String: String] {
        runtime.cancelSubmit()
        func failure(_ reason: String) -> [String: String] { ["result": "not_submitted", "reason": reason] }
        guard !text.isEmpty else { return failure("empty_text") }
        let output = settings.outputText(text)
        if settings.method == .none {
            if settings.keepClipboard, !runtime.clipboard(output, true) { return failure("clipboard_write_failed") }
            return ["result": "saved", "reason": "paste_disabled"]
        }
        guard runtime.trusted() else { return failure("accessibility_denied") }
        guard let front = runtime.frontmost() else { return failure("no_frontmost_app") }
        let contextualOutput = settings.outputText(contextualize(text, context: runtime.context(front.pid)))
        if front.pid == runtime.ownPID {
            guard runtime.practice(contextualOutput) else { return failure("own_app_focused") }
            return ["result": "submitted", "target_bundle": front.bundle, "method": "practice"]
        }
        if settings.method == .clipboard || settings.keepClipboard {
            guard runtime.clipboard(contextualOutput, settings.keepClipboard) else { return failure("clipboard_write_failed") }
        }
        // Clipboard work must not cause insertion into a newly focused app.
        guard runtime.frontmost()?.pid == front.pid else { return failure("focus_changed") }
        guard runtime.send(contextualOutput, settings.method, front.pid) else { return failure("input_not_submitted") }
        runtime.enqueue(settings.autoSubmit, front.pid)
        return ["result": "submitted", "target_bundle": front.bundle, "method": settings.method.rawValue]
    }
    static func contextualize(_ text: String, context: TextContext?) -> String {
        guard let context else { return text }
        var result = text.trimmingCharacters(in: .whitespaces)
        guard !result.isEmpty else { return text }

        let trailingBefore = context.before.suffix(context.before.reversed().prefix(while: { $0.isWhitespace }).count)
        let trimmedBefore = context.before.dropLast(trailingBefore.count)
        let startsSentence = trimmedBefore.isEmpty || trailingBefore.contains(where: { $0.isNewline })
            || trimmedBefore.last.map { ".!?\u{2026}".contains($0) } == true
        result = adjustingInitialCase(result, startsSentence: startsSentence)

        let firstAfter = context.after.first
        let continuesWithWord = firstAfter.map { $0.isLetter || $0.isNumber || "\"'\u{201c}\u{2018}".contains($0) } == true
        if !startsSentence && continuesWithWord {
            while let last = result.last, ".!?\u{2026}".contains(last) { result.removeLast() }
            result = result.trimmingCharacters(in: .whitespaces)
        } else if let firstAfter, ".,!?;:\u{2026})]}".contains(firstAfter),
                  let last = result.last, ".,!?;:\u{2026}".contains(last) {
            result.removeLast()
        }

        if let before = context.before.last, !before.isWhitespace,
           let first = result.first, !first.isWhitespace,
           !".,!?;:\u{2026})]}".contains(first), !"([{\"'\u{201c}\u{2018}".contains(before) {
            result.insert(" ", at: result.startIndex)
        }
        if let after = context.after.first, !after.isWhitespace,
           let last = result.last, !last.isWhitespace,
           !".,!?;:\u{2026})]}".contains(after), !"([{\"'\u{201c}\u{2018}".contains(last) {
            result.append(" ")
        }
        return result
    }
    private static func adjustingInitialCase(_ text: String, startsSentence: Bool) -> String {
        guard let index = text.firstIndex(where: \.isLetter) else { return text }
        let end = text[index...].firstIndex(where: { $0.isWhitespace || $0.isPunctuation }) ?? text.endIndex
        let token = String(text[index..<end])
        if !startsSentence && token.caseInsensitiveCompare("I") == .orderedSame { return text }
        guard startsSentence ? token.first?.isLowercase == true : token.first?.isUppercase == true else { return text }
        if !startsSentence && token.dropFirst().allSatisfy({ $0.isUppercase || !$0.isLetter }) { return text }
        var output = text
        let replacement = startsSentence ? String(text[index]).uppercased() : String(text[index]).lowercased()
        output.replaceSubrange(index...index, with: replacement)
        return output
    }
    private static func focusedTextContext(_ pid: Int32) -> TextContext? {
        let application = AXUIElementCreateApplication(pid)
        // The system default is six seconds; a busy app must not hold up the paste.
        AXUIElementSetMessagingTimeout(application, 0.3)
        guard let focused = attribute(application, kAXFocusedUIElementAttribute as CFString),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeDowncast(focused, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, 0.3)
        if let subrole = attribute(element, kAXSubroleAttribute as CFString) as? String,
           subrole == "AXSecureTextField" { return nil }
        guard let rangeValue = attribute(element, kAXSelectedTextRangeAttribute as CFString),
              CFGetTypeID(rangeValue) == AXValueGetTypeID() else { return nil }
        var selected = CFRange()
        guard AXValueGetValue(unsafeDowncast(rangeValue, to: AXValue.self), .cfRange, &selected),
              selected.location >= 0, selected.length >= 0 else { return nil }

        if let value = attribute(element, kAXValueAttribute as CFString) as? String {
            let text = value as NSString
            guard selected.location + selected.length <= text.length else { return nil }
            let beforeStart = max(0, selected.location - 256)
            let afterStart = selected.location + selected.length
            return TextContext(before: text.substring(with: NSRange(location: beforeStart, length: selected.location - beforeStart)),
                               after: text.substring(with: NSRange(location: afterStart, length: min(256, text.length - afterStart))))
        }

        let count = (attribute(element, "AXNumberOfCharacters" as CFString) as? NSNumber)?.intValue
        guard let count, selected.location + selected.length <= count else { return nil }
        let beforeStart = max(0, selected.location - 256), afterStart = selected.location + selected.length
        guard let before = string(element, range: CFRange(location: beforeStart, length: selected.location - beforeStart)),
              let after = string(element, range: CFRange(location: afterStart, length: min(256, count - afterStart))) else { return nil }
        return TextContext(before: before, after: after)
    }
    private static func attribute(_ element: AXUIElement, _ name: CFString) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name, &value) == .success ? value : nil
    }
    private static func string(_ element: AXUIElement, range: CFRange) -> String? {
        var range = range
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value) == .success else { return nil }
        return value as? String
    }
    static func insertPractice(_ text: String, responder: NSResponder?) -> Bool {
        guard let editor = responder as? NSTextView, editor.isEditable,
              editor.identifier?.rawValue == "lillo-dictation-practice" else { return false }
        editor.insertText(text, replacementRange: editor.selectedRange())
        return true
    }
    /// UTF-16 packets never split a surrogate pair. Each event stays below 20 units.
    static func unicodePackets(_ text: String) -> [[UInt16]] {
        var packets: [[UInt16]] = []; var current: [UInt16] = []
        for scalar in text.unicodeScalars {
            let units = Array(String(scalar).utf16)
            if current.count + units.count > 20 { packets.append(current); current = [] }
            current.append(contentsOf: units)
        }
        if !current.isEmpty { packets.append(current) }
        return packets
    }
    private static func send(_ text: String, method: NativeOutputSettings.Method, pid: Int32) -> Bool {
        let packets: [[UInt16]] = method == .direct ? unicodePackets(text) : [[]]
        for packet in packets {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let down = CGEvent(keyboardEventSource: nil, virtualKey: method == .direct ? 0 : 9, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: method == .direct ? 0 : 9, keyDown: false) else { return false }
            if method == .direct {
                packet.withUnsafeBufferPointer {
                    down.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
                    up.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
                }
            } else { down.flags = .maskCommand; up.flags = .maskCommand }
            down.postToPid(pid); up.postToPid(pid)
        }
        return true
    }
}
