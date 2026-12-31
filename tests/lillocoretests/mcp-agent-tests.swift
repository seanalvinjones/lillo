import AppKit
import Foundation
import SwiftUI
import Testing
@testable import LilloCore
@testable import LilloNative

@Suite struct MCPAgentTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lillo-agents-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func note(_ name: String, _ time: Double, id: String, in folder: URL) throws {
        try JSONSerialization.data(withJSONObject: ["name": name, "connected": time]).write(to: folder.appendingPathComponent(id + ".json"))
    }

    @Test func inviteCarriesValidSettingsForAnyInstallPath() throws {
        for path in ["/Applications/Lillo.app/Contents/Resources/mcp/lillo.py", "/Users/a b/\"odd\"/lillo.py"] {
            let object = try #require(JSONSerialization.jsonObject(with: Data(MCPInvite.json(server: path).utf8)) as? [String: [String: [String: Any]]])
            let entry = try #require(object["mcpServers"]?["lillo"])
            #expect(entry["command"] as? String == "/usr/bin/python3")
            #expect(entry["args"] as? [String] == ["-I", path])
            #expect(MCPInvite.message(server: path).contains(MCPInvite.json(server: path)))
        }
    }

    @Test func notesListNewestFirstAndDisconnectIsReversible() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MCPAgentStore(folder: root)
        #expect(MCPAgentStore(folder: root.appendingPathComponent("missing")).agents().isEmpty)
        try note("cursor-vscode", 100, id: "a", in: root)
        try note("my_local-mcp-client", 200, id: "b", in: root)
        try note("antigravity-client", 300, id: "c", in: root)
        try Data("damaged".utf8).write(to: root.appendingPathComponent("d.json"))
        #expect(store.agents().map(\.displayName) == ["Antigravity", "My Local", "Cursor Vscode"])
        let local = try #require(store.agents().first { $0.id == "b" })
        try store.setOff(true, local)
        #expect(store.agents().filter { $0.off }.map { $0.id } == ["b"])
        try store.setOff(false, local)
        try store.setOff(false, local)
        #expect(store.agents().filter { $0.off }.isEmpty)
        store.forget(.antigravity)
        #expect(store.agents().map(\.id) == ["b", "a"])
    }

    @Test func connectedNeedsARealConnectionNotOnlySettings() {
        let now = Date()
        let seen = MCPAgent(id: "x", name: "antigravity-client", connected: now, off: false)
        #expect(seen.client == .antigravity)
        #expect(MCPStatus.of("Configured", client: .antigravity, seen: nil) == .waiting("Restart Antigravity to finish"))
        #expect(MCPStatus.of("Configured", client: .antigravity, seen: seen).label(now: now) == "Connected just now")
        #expect(MCPStatus.of("Not connected", client: .antigravity, seen: seen) == .off("Not connected"))
        #expect(MCPStatus.of(nil, client: .codex, seen: nil) == .checking)
        for (name, client) in [("claude-ai", MCPClient.desktop), ("claude-code", .code), ("codex-mcp-client", .codex)] {
            #expect(MCPAgent(id: "x", name: name, connected: now, off: false).client == client)
        }
        #expect(MCPAgent(id: "x", name: "opencode", connected: now, off: false).client == nil)
    }

    @Test func checkingSaysWhatWorksAndWhatIsLeft() {
        let on = MCPStatus.connected(Date()), wait = MCPStatus.waiting("Restart Codex to finish"), off = MCPStatus.off("Not connected")
        #expect(MCPStatus.summary(serverWorks: false, [on]).contains("didn’t start"))
        #expect(MCPStatus.summary(serverWorks: true, [off, off]) == "Lillo is working. No assistants are connected yet.")
        #expect(MCPStatus.summary(serverWorks: true, [on, off]) == "Everything is working. 1 assistant connected.")
        #expect(MCPStatus.summary(serverWorks: true, [on, wait]) == "Lillo is working. Restart Codex to finish.")
        #expect(MCPStatus.summary(serverWorks: true, [wait, wait]) == "Lillo is working. 2 assistants need a restart to finish.")
        #expect(MCPStatus.summary(serverWorks: true, [on, wait, .problem("x")]).contains("needs attention"))
    }

    @Test func serverCheckStartsTheRealServerAndNoticesABrokenOne() async throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("mcp/lillo.py")
        #expect(await MCPBridge.serverWorks(script: script))
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let broken = root.appendingPathComponent("broken.py")
        try Data("raise SystemExit(1)".utf8).write(to: broken)
        #expect(await MCPBridge.serverWorks(script: broken) == false)
        #expect(await MCPBridge.serverWorks(script: nil) == false)
    }

    @Test func eachTabOffersItsOwnText() {
        #expect(NativeMCPInviteCard.Tab.message.text == MCPInvite.message())
        #expect(NativeMCPInviteCard.Tab.settings.text == MCPInvite.json())
    }

    /// Images for the guides. Everything shown is made up.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"] != nil))
    func connectionsAndMeetingOptionsRenderOffscreen() async throws {
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LILLO_NATIVE_SNAPSHOT_DIR"]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try note("antigravity-client", Date().timeIntervalSince1970, id: "a", in: root)
        try note("opencode", Date().timeIntervalSince1970 - 1, id: "b", in: root)
        for dark in [false, true] {
            let scheme: ColorScheme = dark ? .dark : .light
            let page = HStack(spacing: 0) {
                NativeSidebar(page: .constant(.mcp))
                NativeMCPView(store: MCPAgentStore(folder: root), states: [.antigravity: "Configured", .desktop: "Not connected", .codex: "Configured"], note: "Lillo is working. Restart Codex to finish.")
            }.font(NativeTypography.body()).foregroundStyle(NativePalette.text(scheme)).background(NativePalette.background(scheme))
            try await render(AnyView(page), CGSize(width: 744, height: 940), dark, output.appendingPathComponent("current-mcp-\(dark ? "dark" : "light").png"))
            let settings = NativeMCPInviteCard(tab: .settings).padding(20).background(NativePalette.background(scheme))
            try await render(AnyView(settings), CGSize(width: 520, height: 260), dark, output.appendingPathComponent("mcp-settings-\(dark ? "dark" : "light").png"))
            let menu = NativeMeetingOptionsMenu(title: .constant(""), prompt: .constant(true), summarize: .constant(true), locked: false, importTranscript: {})
            try await render(AnyView(menu), CGSize(width: 250, height: 176), dark, output.appendingPathComponent("meeting-options-\(dark ? "dark" : "light").png"))
        }
    }
    @MainActor private func render(_ content: AnyView, _ size: CGSize, _ dark: Bool, _ file: URL) async throws {
        let view = NSHostingView(rootView: content.frame(width: size.width, height: size.height).environment(\.colorScheme, dark ? .dark : .light))
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.contentView = nil; window.close() }
        try await Task.sleep(for: .milliseconds(300))
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
        #expect(!window.isVisible)
    }
}
