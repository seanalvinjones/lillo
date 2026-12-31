import Foundation
import Testing
@testable import LilloNative

@MainActor
struct PasteClipboardTests {
    @Test func newerCopiesAndExplicitKeepSurvivePendingRestores() {
        var revision = 0
        var text = "original"
        var delayed: [@MainActor () -> Void] = []
        let transfer = NativeClipboardTransfer(runtime: .init(
            revision: { revision }, snapshot: { [[("text", Data(text.utf8))]] },
            writeText: { value, _ in text = value; revision += 1; return true },
            restore: { text = String(decoding: $0[0][0].1, as: UTF8.self); revision += 1 },
            schedule: { delayed.append($0) }))
        #expect(transfer.prepare("first", keep: false))
        text = "user copied"; revision += 1
        delayed.removeFirst()()
        #expect(text == "user copied")
        #expect(transfer.prepare("second", keep: false))
        #expect(transfer.prepare("keep this", keep: true))
        for callback in delayed { callback() }
        #expect(text == "keep this")
    }

    @Test func failedWriteRestoresEveryOriginalFormat() {
        var revision = 0
        var content: NativeClipboardTransfer.Snapshot = [[("text", Data("original".utf8)), ("rich", Data([1, 2, 3]))]]
        let transfer = NativeClipboardTransfer(runtime: .init(
            revision: { revision }, snapshot: { content },
            writeText: { _, _ in content = []; revision += 1; return false },
            restore: { content = $0; revision += 1 }, schedule: { _ in }))
        #expect(!transfer.prepare("dictation", keep: false))
        #expect(content.first?.count == 2)
        #expect(content.first?.last?.1 == Data([1, 2, 3]))
    }
    @Test func rapidDictationsRestoreOriginalClipboardRatherThanPreviousTranscript() {
        var revision = 0
        var content: NativeClipboardTransfer.Snapshot = [[("public.utf8-plain-text", Data("original".utf8))]]
        let original = content
        var delayed: [@MainActor () -> Void] = []
        let transfer = NativeClipboardTransfer(runtime: .init(
            revision: { revision }, snapshot: { content },
            writeText: { value, _ in content = [[("public.utf8-plain-text", Data(value.utf8))]]; revision += 1; return true },
            restore: { content = $0; revision += 1 }, schedule: { delayed.append($0) }))
        for index in 0..<20 { #expect(transfer.prepare("dictation \(index)", keep: false)) }
        for callback in delayed { callback() }
        #expect(content.first?.first?.1 == original.first?.first?.1)
    }
}
