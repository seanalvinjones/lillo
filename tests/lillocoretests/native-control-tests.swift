import Foundation
import Darwin
import Testing
@testable import LilloCore
@testable import LilloNative

private func controlRequest(_ endpoint: URL, _ data: Data) throws -> Data {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.ENFILE) }
    defer { close(fd) }
    var timeout = timeval(tv_sec: 5, tv_usec: 0), enabled: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    _ = withUnsafeMutableBytes(of: &address.sun_path) { bytes in
        endpoint.path.withCString { memcpy(bytes.baseAddress!, $0, strlen($0) + 1) }
    }
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }
    data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            let sent = send(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, 0)
            if sent <= 0 { break }; offset += sent
        }
    }
    _ = Darwin.shutdown(fd, SHUT_WR)
    var output = Data(), buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = recv(fd, &buffer, buffer.count, 0)
        if count <= 0 { break }
        output.append(contentsOf: buffer.prefix(count))
    }
    return output
}

struct NativeControlTransportTests {
    @Test func privateSocketHandlesTwentyRequestsRejectsOversizeAndCleansUp() async throws {
        let directory = URL(fileURLWithPath: "/tmp/lillo-control-test-" + UUID().uuidString)
        let server = try LocalControlServer(directory: directory) { $0 }
        defer { server.stop() }
        let permissions = try FileManager.default.attributesOfItem(atPath: server.endpoint.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
        for i in 0..<20 {
            let data = Data("request-\(i)".utf8)
            let response = try await Task.detached { try controlRequest(server.endpoint, data) }.value
            #expect(response == data)
        }
        let oversized = try await Task.detached { try controlRequest(server.endpoint, Data(repeating: 65, count: 140_000)) }.value
        #expect(oversized.isEmpty)
        let recovery = try await Task.detached { try controlRequest(server.endpoint, Data("recovered".utf8)) }.value
        #expect(recovery == Data("recovered".utf8))
        #expect(throws: (any Error).self) { try LocalControlServer(directory: directory) { $0 } }
        server.stop(); server.stop()
        for _ in 0..<100 {
            if !FileManager.default.fileExists(atPath: directory.path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}

@MainActor
struct NativeControlRouterTests {
    @Test func modelControlsExposeAndAcceptOnlyTheApprovedThree() async throws {
        let suite = "lillo-approved-models-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let models = NativeModelSettings(runtime: NativeModelRuntime(initial: .redux, defaults: defaults,
            unavailableReason: { nil }, supportsAdditionalModels: { true }, replace: { _ in }, warm: {}))
        let router = NativeControlRouter(models: models, state: { [:] }, skip: {}, cancel: {})
        let listed = await router.handle(Data(#"{"operation":"models.list","payload":{}}"#.utf8))
        let object = try #require(JSONSerialization.jsonObject(with: listed) as? [String: Any])
        let result = try #require(object["result"] as? [[String: Any]])
        #expect(result.compactMap { $0["id"] as? String } == ["redux", "v3", "v2"])
        let hidden = await router.handle(Data(#"{"operation":"models.select","payload":{"model_id":"sensevoice"}}"#.utf8))
        #expect((try JSONSerialization.jsonObject(with: hidden) as? [String: Any])?["ok"] as? Bool == false)
        #expect(models.selected == .redux)
    }
    @Test(.enabled(if: lilloCommandInstalled)) func installedQuitAcknowledgesBeforeTerminatingAndRejectsFurtherMutations() async throws {
        let suite = "lillo-quit-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let models = NativeModelSettings(runtime: NativeModelRuntime(initial: .redux, defaults: defaults,
            unavailableReason: { nil }, supportsAdditionalModels: { true }, replace: { _ in }, warm: {}))
        var quits = 0, skips = 0
        let router = NativeControlRouter(models: models, state: { ["runtime": "swiftui", "binary": "/fixture/LilloNative"] },
            skip: { skips += 1 }, cancel: {}, quit: { quits += 1 })
        let quitRequest = Data(#"{"operation":"app.quit","payload":{}}"#.utf8)
        let acknowledgement = await router.handle(quitRequest)
        #expect((try JSONSerialization.jsonObject(with: acknowledgement) as? [String: Any])?["ok"] as? Bool == true)
        #expect(quits == 0, "Quit cannot run before its acknowledgement is sent")
        let server = try LocalControlServer(directory: URL(fileURLWithPath: "/tmp/lillo-quit-" + UUID().uuidString),
            replied: { await router.didReply(to: $0) }) { await router.handle($0) }
        defer { router.stop(); server.stop() }
        let endpoint = server.endpoint
        for command in ["status", "quit", "quit"] {
            let output = try await Task.detached {
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = ["lillo", "--json", "app", command]
                var environment = ProcessInfo.processInfo.environment
                environment["LILLO_NATIVE_DATA"] = "/fixture"
                environment["LILLO_CONTROL_SOCKET"] = endpoint.path
                process.environment = environment; process.standardOutput = pipe
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw CocoaError(.executableRuntimeMismatch) }
                return data
            }.value
            let result = try #require(JSONSerialization.jsonObject(with: output) as? [String: Any])
            #expect(result[command == "status" ? "running" : "accepted"] as? Bool == true)
        }
        for _ in 0..<100 { if quits == 1 { break }; await Task.yield() }
        #expect(quits == 1)
        let rejected = await router.handle(Data(#"{"operation":"dictation.skip","payload":{}}"#.utf8))
        #expect((try JSONSerialization.jsonObject(with: rejected) as? [String: Any])?["ok"] as? Bool == false)
        #expect(skips == 0)
    }
    @Test(.enabled(if: lilloCommandInstalled)) func installedCLIReadsRealNativeSocketAndRoutesOnlyExplicitActions() async throws {
        let suite = "lillo-control-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var skipped = 0, cancelled = 0
        var clipboardSink: [String] = []
        let copying = NativeCopyCommands(read: { kind in
            kind == .dictation ? "Recovered dictation" : "Recovered meeting"
        }, write: { clipboardSink.append($0); return true })
        let models = NativeModelSettings(runtime: NativeModelRuntime(initial: .redux, defaults: defaults,
            unavailableReason: { nil }, supportsAdditionalModels: { true }, replace: { _ in }, warm: {}))
        let router = NativeControlRouter(models: models, state: { ["runtime": "fixture"] },
            skip: { skipped += 1 }, cancel: { cancelled += 1 }, copying: copying)
        let server = try LocalControlServer(directory: URL(fileURLWithPath: "/tmp/lillo-router-test-" + UUID().uuidString)) {
            await router.handle($0)
        }
        defer { router.stop(); server.stop() }
        let endpoint = server.endpoint
        let dataRoot = FileManager.default.temporaryDirectory.appendingPathComponent("lillo-control-data-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dataRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dataRoot) }
        let descriptor = dataRoot.appendingPathComponent("native-control.json")
        try JSONSerialization.data(withJSONObject: ["runtime": "swiftui", "socket": endpoint.path]).write(to: descriptor)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: descriptor.path)
        let output = try await Task.detached {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["lillo", "--json", "model", "status"]
            var environment = ProcessInfo.processInfo.environment
            environment.removeValue(forKey: "LILLO_CONTROL_SOCKET")
            environment["LILLO_NATIVE_DATA"] = dataRoot.path
            process.environment = environment; process.standardOutput = pipe; process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw NSError(domain: "LilloFixtureCLI", code: Int(process.terminationStatus),
                    userInfo: [NSLocalizedDescriptionKey: "model status: " + String(decoding: data, as: UTF8.self)])
            }
            return data
        }.value
        let status = try #require(JSONSerialization.jsonObject(with: output) as? [String: Any])
        #expect(status["selected_model"] as? String == "redux")
        #expect(skipped == 0 && cancelled == 0)
        for _ in 0..<20 {
            for kind in ["dictation", "meeting"] {
                let copied = try await Task.detached {
                    let process = Process(), pipe = Pipe()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                    process.arguments = ["lillo", "--json", kind, "copy-latest"]
                    var environment = ProcessInfo.processInfo.environment
                    environment.removeValue(forKey: "LILLO_CONTROL_SOCKET")
                    environment["LILLO_NATIVE_DATA"] = dataRoot.path
                    process.environment = environment; process.standardOutput = pipe; process.standardError = pipe
                    try process.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else {
                        throw NSError(domain: "LilloFixtureCLI", code: Int(process.terminationStatus),
                            userInfo: [NSLocalizedDescriptionKey: "\(kind) copy-latest: " + String(decoding: data, as: UTF8.self)])
                    }
                    return data
                }.value
                let result = try #require(JSONSerialization.jsonObject(with: copied) as? [String: Any])
                #expect(result["copied"] as? Bool == true)
                #expect(clipboardSink.last == "Recovered \(kind)")
            }
        }
        #expect(clipboardSink.count == 40)
        for index in 0..<20 {
            let choice = index.isMultiple(of: 2) ? "v3" : "redux"
            let request = try JSONSerialization.data(withJSONObject: ["operation": "models.select", "payload": ["model_id": choice]])
            let response = try await Task.detached { try controlRequest(endpoint, request) }.value
            let result = try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
            #expect(result["ok"] as? Bool == true)
            for _ in 0..<100 {
                if models.selected.rawValue == choice && models.preparing == nil { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(models.selected.rawValue == choice)
            #expect(defaults.string(forKey: "nativeTranscriptionModel") == choice)
        }
        for operation in ["dictation.skip", "dictation.cancel", "unknown"] {
            let request = try JSONSerialization.data(withJSONObject: ["operation": operation, "payload": [:]] as [String: Any])
            let response = try await Task.detached { try controlRequest(endpoint, request) }.value
            let result = try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
            #expect(result["ok"] as? Bool == (operation != "unknown"))
        }
        #expect(skipped == 1 && cancelled == 1)
        let malformed = await router.handle(Data("{}".utf8))
        #expect((try JSONSerialization.jsonObject(with: malformed) as? [String: Any])?["ok"] as? Bool == false)
        router.stop()
        let rejected = await router.handle(Data(#"{"operation":"dictation.skip","payload":{}}"#.utf8))
        #expect((try JSONSerialization.jsonObject(with: rejected) as? [String: Any])?["ok"] as? Bool == false)
        #expect(skipped == 1)
    }
}
