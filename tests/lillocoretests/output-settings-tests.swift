import Foundation
import Testing
@testable import LilloNative

@MainActor
struct OutputSettingsTests {
    @Test func pasteAdaptsCaseSpacingAndPunctuationToTheCursor() throws {
        let suite = "lillo-context-paste-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = NativeOutputSettings(defaults: defaults, legacy: nil)
        settings.method = .direct
        var sent = ""
        var context = NativePaste.TextContext(before: "This is a ", after: "sentence.")
        let runtime = NativePaste.Runtime(trusted: { true }, frontmost: { (10, "fixture") }, ownPID: 99,
            clipboard: { _, _ in true }, send: { text, _, _ in sent = text; return true }, cancelSubmit: {}, enqueue: { _, _ in },
            context: { _ in context })
        _ = NativePaste.perform("Helpful addition.", settings: settings, runtime: runtime)
        #expect(sent == "helpful addition ")
        context = NativePaste.TextContext(before: "Previous sentence. ", after: "")
        _ = NativePaste.perform("helpful addition", settings: settings, runtime: runtime)
        #expect(sent == "Helpful addition")
        context = NativePaste.TextContext(before: "Hello", after: "world")
        _ = NativePaste.perform("there", settings: settings, runtime: runtime)
        #expect(sent == " there ")
        context = NativePaste.TextContext(before: "Question?\n  ", after: "")
        _ = NativePaste.perform("a fresh answer.", settings: settings, runtime: runtime)
        #expect(sent == "A fresh answer.")
        context = NativePaste.TextContext(before: "Hello ", after: ", friend")
        _ = NativePaste.perform("world.", settings: settings, runtime: runtime)
        #expect(sent == "world")
        #expect(NativePaste.contextualize("Untouched.", context: nil) == "Untouched.")
        settings.trailingSpace = true
        context = NativePaste.TextContext(before: "", after: "")
        _ = NativePaste.perform("hello", settings: settings, runtime: runtime)
        #expect(sent == "Hello ")
    }

    @Test func practicePasteNeverUsesClipboardGlobalKeysOrAutoSubmit() throws {
        let suite = "lillo-practice-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = NativeOutputSettings(defaults: defaults, legacy: nil)
        settings.method = .clipboard
        var inserted = 0, outside = 0
        let runtime = NativePaste.Runtime(trusted: { true }, frontmost: { (99, "fixture") }, ownPID: 99,
            clipboard: { _, _ in outside += 1; return true }, send: { _, _, _ in outside += 1; return true },
            cancelSubmit: {}, enqueue: { _, _ in outside += 1 }, practice: { _ in inserted += 1; return true })
        for _ in 0..<20 {
            #expect(NativePaste.perform("practice", settings: settings, runtime: runtime)["method"] == "practice")
        }
        #expect(inserted == 20 && outside == 0)
    }

    @Test func pasteMethodsKeepClipboardAndAutoSubmitSemanticsAcrossTwentyCycles() throws {
        let suite = "lillo-method-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = NativeOutputSettings(defaults: defaults, legacy: Data(#"{"settings":{"paste_method":"direct"}}"#.utf8))
        #expect(settings.method == .direct)
        var writes = 0; var keys = 0; var submits = 0; var cancellations = 0
        var target: Int32? = 10; var permitted = true; var writeOK = true; var moveFocus = false
        let runtime = NativePaste.Runtime(trusted: { permitted }, frontmost: { target.map { ($0, "fixture") } }, ownPID: 99,
            clipboard: { _, _ in writes += 1; if moveFocus { target = 20 }; return writeOK },
            send: { _, _, _ in keys += 1; return true }, cancelSubmit: { cancellations += 1 }, enqueue: { _, _ in submits += 1 })
        for _ in 0..<20 {
            for method in NativeOutputSettings.Method.allCases {
                settings.method = method; settings.keepClipboard = false
                let before = (writes, keys, submits)
                let result = NativePaste.perform("hello", settings: settings, runtime: runtime)
                #expect(result["result"] == (method == .none ? "saved" : "submitted"))
                #expect(writes - before.0 == (method == .clipboard ? 1 : 0))
                #expect(keys - before.1 == (method == .none ? 0 : 1))
                #expect(submits - before.2 == (method == .none ? 0 : 1))
                #expect(NativeOutputSettings(defaults: defaults, legacy: nil).method == method)
            }
        }
        settings.method = .none; settings.keepClipboard = true
        let priorKeys = keys
        #expect(NativePaste.perform("copy only", settings: settings, runtime: runtime)["result"] == "saved")
        #expect(keys == priorKeys)
        settings.method = .clipboard; moveFocus = true
        #expect(NativePaste.perform("focus", settings: settings, runtime: runtime)["reason"] == "focus_changed")
        moveFocus = false; writeOK = false
        #expect(NativePaste.perform("failure", settings: settings, runtime: runtime)["reason"] == "clipboard_write_failed")
        permitted = false
        #expect(NativePaste.perform("denied", settings: settings, runtime: runtime)["reason"] == "accessibility_denied")
        permitted = true; target = 99
        #expect(NativePaste.perform("own app", settings: settings, runtime: runtime)["reason"] == "own_app_focused")
        #expect(keys == priorKeys && cancellations == 65)
    }
    @Test func directUnicodePacketsReconstructEmojiCombiningMarksAndLongText() {
        let text = String(repeating: "Cafe\u{301} 🧑🏽‍💻 日本語\n", count: 100)
        let packets = NativePaste.unicodePackets(text)
        #expect(packets.allSatisfy { !$0.isEmpty && $0.count <= 20 })
        #expect(packets.map { String(decoding: $0, as: UTF16.self) }.joined() == text)
        #expect(NativePaste.unicodePackets("").isEmpty)
    }

    @Test func autoSubmitNeverFollowsFocusChangesOrOvertakesANewerPaste() {
        var target: Int32? = 10
        var queued: [@MainActor () -> Void] = []
        var sent: [NativeOutputSettings.Submit] = []
        let submit = NativeAutoSubmit(frontmost: { target }, send: { key, _ in sent.append(key) }, schedule: { queued.append($0) })
        submit.enqueue(.enter, destination: 10)
        target = 20
        queued.removeFirst()()
        #expect(sent.isEmpty)
        target = 10
        for _ in 0..<20 { submit.enqueue(.enter, destination: 10) }
        submit.enqueue(.commandEnter, destination: 10)
        for callback in queued { callback() }
        #expect(sent == [.commandEnter])
        queued.removeAll()
        submit.enqueue(.enter, destination: 10)
        submit.cancel()
        queued.removeFirst()()
        #expect(sent == [.commandEnter])
    }
    @Test func legacyOutputChoicesImportAndNativeOverridesPersist() throws {
        let suite = "lillo-output-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = Data(#"{"settings":{"clipboard_handling":"copy_to_clipboard","append_trailing_space":true,"auto_submit":true,"auto_submit_key":"cmd_enter"}}"#.utf8)
        let settings = NativeOutputSettings(defaults: defaults, legacy: legacy)
        #expect(settings.keepClipboard)
        #expect(settings.outputText("Hello") == "Hello ")
        #expect(settings.outputText("Hello\n") == "Hello\n")
        #expect(settings.autoSubmit == .commandEnter)
        settings.keepClipboard = false; settings.trailingSpace = false; settings.autoSubmit = .off
        for _ in 0..<20 {
            let reopened = NativeOutputSettings(defaults: defaults, legacy: legacy)
            #expect(!reopened.keepClipboard)
            #expect(reopened.outputText("Hello") == "Hello")
            #expect(reopened.autoSubmit == .off)
        }
    }
}
