import Foundation
import SwiftUI

enum MCPClient: String, CaseIterable, Identifiable, Sendable {
    case codex = "Codex", antigravity = "Antigravity", desktop = "Claude Desktop", code = "Claude Code"
    var id: String { rawValue }
    var key: String { switch self { case .codex: "codex"; case .antigravity: "antigravity"; case .desktop: "desktop"; case .code: "code" } }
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

extension MCPBridge {
    /// Starts Lillo's own server and asks for its tools. It never introduces itself,
    /// so the check leaves no connection note and reads no transcripts.
    static func serverWorks(script: URL? = Bundle.main.url(forResource: "lillo", withExtension: "py", subdirectory: "mcp")) async -> Bool {
        guard let script else { return false }
        return await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: MCPInvite.python)
            process.arguments = ["-I", script.path]
            process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
            let input = Pipe(), output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                let limit = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: limit)
                defer { limit.cancel() }
                // A server that failed to start has already closed its end.
                fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                try input.fileHandleForWriting.write(contentsOf: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8 + [10]))
                try input.fileHandleForWriting.close()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                struct Reply: Decodable { struct Result: Decodable { struct Tool: Decodable { let name: String }; let tools: [Tool] }; let result: Result }
                let tools = try JSONDecoder().decode(Reply.self, from: data).result.tools.map(\.name)
                return process.terminationStatus == 0 && tools.contains("lillo_search") && tools.contains("lillo_read")
            } catch { return false }
        }.value
    }
}

struct NativeMCPView: View {
    @State private var states: [MCPClient: String]
    @State private var agents: [MCPAgent]
    private let store: MCPAgentStore
    private let live: Bool
    @State private var busy: MCPClient?
    @State private var note = ""
    @State private var checking = false
    @State private var confirm: MCPClient?
    @Environment(\.scenePhase) private var scenePhase
    @State private var refreshID = UUID()
    /// Fixed states are for offscreen rendering, which must not read real settings.
    init(store: MCPAgentStore = MCPAgentStore(), states: [MCPClient: String]? = nil, note: String = "") {
        self.store = store
        live = states == nil
        _states = State(initialValue: states ?? [:])
        _agents = State(initialValue: store.agents())
        _note = State(initialValue: note)
    }
    /// True when every assistant was read and nothing newer replaced this pass.
    @discardableResult private func refresh() async -> Bool {
        guard live, busy == nil else { return false }
        let token = UUID()
        refreshID = token
        return await withTaskGroup(of: (MCPClient, String).self) { group in
            for client in MCPClient.allCases { group.addTask { (client, await MCPBridge.run(client, action: "status")) } }
            for await (client, state) in group {
                guard token == refreshID, busy == nil, !Task.isCancelled else { return false }
                states[client] = state
            }
            return true
        }
    }
    private func status(_ client: MCPClient) -> MCPStatus {
        .of(states[client], client: client, seen: agents.first { $0.client == client })
    }
    private func check() {
        guard live, !checking, busy == nil else { return }
        checking = true
        note = ""
        Task {
            defer { checking = false }
            // Long enough to see that something happened.
            async let pause: Void? = try? Task.sleep(for: .milliseconds(600))
            async let server = MCPBridge.serverWorks()
            let complete = await refresh()
            let works = await server
            _ = await pause
            agents = store.agents()
            guard complete, busy == nil else { return }
            let others = agents.filter { $0.client == nil && !$0.off }.map { MCPStatus.connected($0.connected) }
            note = MCPStatus.summary(serverWorks: works, MCPClient.allCases.map(status) + others)
            AccessibilityNotification.Announcement(note).post()
        }
    }
    private func update(_ client: MCPClient, connect: Bool) {
        refreshID = UUID()
        busy = client
        note = ""
        Task {
            let result = await MCPBridge.run(client, action: connect ? "connect" : "disconnect")
            states[client] = result
            if !connect && result == "Not connected" { store.forget(client); agents = store.agents() }
            // After connecting, the row itself says what to do next.
            note = result == (connect ? "Configured" : "Not connected")
                ? (connect ? "" : "Disconnected. Restart \(client.rawValue) to apply the change.")
                : "Couldn’t update \(client.rawValue). Check its configuration and try again."
            busy = nil
            await refresh()
        }
    }
    private func setOff(_ off: Bool, _ agent: MCPAgent) {
        do { try store.setOff(off, agent); note = "" }
        catch { note = "Couldn’t update \(agent.displayName). Try again." }
        agents = store.agents()
    }
    @State private var claudeTarget: MCPClient = .desktop
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("MCP").font(NativeTypography.section)
                Text("Let an assistant search your saved meetings and dictations on this Mac.").foregroundStyle(.lilloSecondary)
                VStack(alignment: .leading, spacing: 12) {
                    NativeSettingsGroup(title: "Connections") {
                        ForEach([MCPClient.antigravity, claudeTarget, .codex], id: \.self) { client in
                            let state = states[client]
                            let connected = state == "Configured"
                            NativeMCPRow(title: client == claudeTarget ? "Claude" : client.rawValue, status: status(client)) {
                                if client == claudeTarget {
                                    NativeChoice(title: "Claude app", selection: $claudeTarget,
                                        options: [(.desktop, "Desktop"), (.code, "Code")], fixedWidth: 112)
                                        .disabled(busy != nil)
                                }
                                if busy == client || state == nil { ProgressView().controlSize(.small) }
                                else if connected || state == "Not connected" {
                                    Button(connected ? "Disconnect" : "Connect") {
                                        if connected { update(client, connect: false) }
                                        else { confirm = client }
                                    }.buttonStyle(NativeControlButtonStyle(primary: !connected)).disabled(busy != nil || checking)
                                }
                            }
                            if client != .codex { NativeDivider() }
                        }
                        // Agents that connected themselves with the pasted message.
                        ForEach(agents.filter { $0.client == nil }) { agent in
                            NativeDivider()
                            NativeMCPRow(title: agent.displayName, status: agent.off ? .off("Disconnected") : .connected(agent.connected)) {
                                Button(agent.off ? "Reconnect" : "Disconnect") { setOff(!agent.off, agent) }
                                    .buttonStyle(NativeControlButtonStyle(primary: agent.off)).disabled(checking)
                            }
                        }
                    }
                    HStack(alignment: .center, spacing: 12) {
                        Button(action: check) {
                            HStack(spacing: 7) {
                                if checking { ProgressView().controlSize(.mini).frame(width: 13, height: 13) }
                                else { Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .medium)).frame(width: 13, height: 13) }
                                Text(checking ? "Checking…" : "Check connections")
                            }
                            .font(NativeTypography.detail)
                        }.buttonStyle(NativeBorderlessButtonStyle()).disabled(busy != nil || checking)
                        if !note.isEmpty {
                            Text(note).font(NativeTypography.detail).foregroundStyle(.lilloSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.padding(.horizontal, 4)
                }
                NativeMCPAgentsGroup()
            }.padding(.horizontal, 28).padding(.top, 56).padding(.bottom, 48)
        }.scrollIndicators(.hidden).task(id: scenePhase) { if !checking { await refresh() } }
        .task {
            // An agent connects from another app, so notice it while this page is open.
            while live, !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                let latest = store.agents()
                if latest != agents { agents = latest; if !checking { await refresh() } }
            }
        }
        .alert(item: $confirm) { client in
            Alert(title: Text("Connect \(client.rawValue)?"),
                  message: Text("Allow this app to search all completed Lillo meetings and dictations and read their text. This applies across projects for your Mac account. The assistant may send text to its provider."),
                  primaryButton: .default(Text("Connect")) { update(client, connect: true) }, secondaryButton: .cancel())
        }
    }
}
