import Foundation
import SwiftUI

enum MCPClient: String, CaseIterable, Identifiable, Sendable {
    case codex = "Codex", desktop = "Claude Desktop", code = "Claude Code"
    var id: String { rawValue }
    var key: String { switch self { case .codex: "codex"; case .desktop: "desktop"; case .code: "code" } }
}

enum MCPBridge {
    static func run(_ client: MCPClient, action: String) async -> String {
        guard let script = Bundle.main.url(forResource: "connect", withExtension: "py", subdirectory: "mcp") else { return "Unavailable" }
        return await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-I", script.path, client.key, action]
            process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do {
                try process.run()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { return "Check Python 3" }
                return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            } catch { return "Check Python 3" }
        }.value
    }
}

struct NativeMCPView: View {
    @State private var states: [MCPClient: String] = [:]
    @State private var busy: MCPClient?
    @State private var note = ""
    @State private var confirm: MCPClient?
    @Environment(\.scenePhase) private var scenePhase
    private func refresh() async {
        for client in MCPClient.allCases {
            guard busy == nil, !Task.isCancelled else { return }
            let state = await MCPBridge.run(client, action: "status")
            if busy == nil && !Task.isCancelled { states[client] = state }
        }
    }
    private func update(_ client: MCPClient, connect: Bool) {
        busy = client
        note = ""
        Task {
            let result = await MCPBridge.run(client, action: connect ? "connect" : "disconnect")
            states[client] = result
            note = result == (connect ? "Configured" : "Not connected")
                ? "Restart \(client.rawValue) to apply the change."
                : "Couldn’t update \(client.rawValue). Check its configuration and try again."
            busy = nil
            await refresh()
        }
    }
    @State private var claudeTarget: MCPClient = .desktop
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("MCP").font(NativeTypography.section)
                Text("Let an assistant search your saved meetings and dictations on this Mac.").foregroundStyle(.lilloSecondary)
                NativeSettingsGroup(title: "Connections") {
                    ForEach([MCPClient.codex, claudeTarget], id: \.self) { client in
                        let state = states[client]
                        let connected = state == "Configured"
                        NativeSettingRow(title: client == .codex ? "Codex" : "Claude", description: state ?? "Checking…") {
                            if client != .codex {
                                NativeChoice(title: "Claude app", selection: $claudeTarget,
                                    options: [(.desktop, "Desktop"), (.code, "Code")], fixedWidth: 112)
                                    .disabled(busy != nil)
                            }
                            if busy == client || state == nil { ProgressView().controlSize(.small) }
                            else if connected || state == "Not connected" {
                                Button(connected ? "Disconnect" : "Connect") {
                                    if connected { update(client, connect: false) }
                                    else { confirm = client }
                                }.buttonStyle(NativeControlButtonStyle(primary: !connected)).disabled(busy != nil)
                            }
                        }
                        if client == .codex { NativeDivider() }
                    }
                }
                Button("Check connections", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .buttonStyle(NativeBorderlessButtonStyle()).disabled(busy != nil).padding(.top, -14)
                if !note.isEmpty { Text(note).font(NativeTypography.detail).foregroundStyle(.lilloSecondary) }
            }.padding(.horizontal, 28).padding(.top, 56).padding(.bottom, 48)
        }.scrollIndicators(.hidden).task(id: scenePhase) { await refresh() }
        .alert(item: $confirm) { client in
            Alert(title: Text("Connect \(client.rawValue)?"),
                  message: Text("Allow this app to search all completed Lillo meetings and dictations and read their text. This applies across projects for your Mac account. The assistant may send text to its provider."),
                  primaryButton: .default(Text("Connect")) { update(client, connect: true) }, secondaryButton: .cancel())
        }
    }
}
