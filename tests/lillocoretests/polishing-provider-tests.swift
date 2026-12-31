import Foundation
import Testing
@testable import LilloCore
@testable import LilloNative

struct PolishingProviderTests {
    @Test func twentyShortDeadlinesDoNotAbortModelPreparation() async throws {
        actor Probe {
            var started = false
            var finished = false
            func begin() { started = true }
            func end() { finished = true }
        }
        let probe = Probe()
        let requests = LocalModelRequests(transport: { request, _ in
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            #expect(body["keep_alive"] as? String == "15m")
            if body["prompt"] as? String == "" {
                await probe.begin()
                try await Task.sleep(for: .milliseconds(250))
                await probe.end()
            }
            return (Data(#"{"response":"Blue notebook."}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        let warming = Task { try await LocalPolisher.warmUp(requests: requests) }
        while !(await probe.started) { await Task.yield() }
        for _ in 0..<20 {
            let result = try await LocalPolisher(requests: requests).polish("blue notebook", budget: .milliseconds(1))
            #expect(result.text == "blue notebook" && result.usedFallback)
        }
        try await warming.value
        #expect(await probe.finished)
        let ready = try await LocalPolisher(requests: requests).polish("blue notebook")
        #expect(ready.text == "Blue notebook." && !ready.usedFallback)
    }

    @Test func importsLegacyReadOnlyAndTwentySavesPreserveSecretsOutsideNewJSON() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("settings_store.json")
        let original = Data(#"{"settings":{"post_process_provider_id":"openai","post_process_models":{"openai":"example-model"},"post_process_api_keys":{"openai":"synthetic-key"}}}"#.utf8)
        try original.write(to: source)
        let store = PolishingConfigurationStore(directory: root)
        var value = try await store.load()
        #expect(value.provider == .openai && value.model == "example-model")
        #expect(try await store.legacyKey(for: .openai) == "synthetic-key")
        for i in 0..<20 {
            var next = value; next.model = "model-\(i)"
            try await store.save(next, expected: value)
            value = try await PolishingConfigurationStore(directory: root).load()
            #expect(value == next)
        }
        let saved = try Data(contentsOf: root.appendingPathComponent("native-preferences/polishing-provider.json"))
        #expect(!String(decoding: saved, as: UTF8.self).contains("synthetic-key"))
        #expect(try Data(contentsOf: source) == original)
        await #expect(throws: (any Error).self) { try await store.save(value, expected: PolishingConfiguration()) }
    }
    @Test func endpointValidationAndAllWireFormats() async throws {
        for provider in PolishingProvider.allCases where provider != .apple {
            var config = PolishingConfiguration(); config.provider = provider; config.model = "fixture-model"
            let expected = config
            let requests = LocalModelRequests(transport: { request, _ in
                #expect(request.url?.absoluteString.hasPrefix(expected.baseURL) == true)
                #expect(request.httpMethod == "POST")
                #expect(request.value(forHTTPHeaderField: expected.provider == .anthropic ? "x-api-key" : "Authorization") == (expected.provider == .anthropic ? "synthetic" : "Bearer synthetic"))
                let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
                #expect(body["model"] as? String == "fixture-model")
                let encoded = String(decoding: request.httpBody!, as: UTF8.self)
                #expect(encoded.contains("blue notebook")); #expect(!encoded.contains("${output}"))
                let response: String
                if expected.provider == .local {
                    #expect(body["think"] as? Bool == false)
                    #expect(body["keep_alive"] as? String == "15m")
                    #expect(request.url?.path == "/api/generate")
                    response = #"{"response":"Blue notebook."}"#
                } else if expected.provider == .anthropic {
                    #expect(request.url?.path == "/v1/messages")
                    #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
                    response = #"{"content":[{"type":"text","text":"Blue notebook."}]}"#
                } else {
                    #expect(request.url?.path.hasSuffix("/chat/completions") == true)
                    response = #"{"choices":[{"message":{"content":"Blue notebook."}}]}"#
                }
                return (Data(response.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
            let result = try await ProviderPolisher(configuration: config, key: "synthetic", requests: requests)
                .polish("blue notebook", instructions: "Clean this transcript: ${output}")
            #expect(result.text == "Blue notebook." && !result.usedFallback)
        }
        var config = PolishingConfiguration(); config.provider = .custom
        for endpoint in ["http://example.com/v1", "https://user:password@example.com/v1", "file:///tmp/key", "https://example.com/v1?api_key=secret", "https://example.com/#fragment"] {
            config.customURL = endpoint
            #expect(throws: (any Error).self) { try config.endpoint("models") }
        }
    }
    @Test func truncatedProviderRepliesPreserveTheWholeDictation() async throws {
        let fixtures: [(PolishingProvider, String)] = [
            (.local, #"{"done_reason":"length","response":"Partial"}"#),
            (.anthropic, #"{"stop_reason":"max_tokens","content":[{"text":"Partial"}]}"#),
            (.openai, #"{"choices":[{"finish_reason":"length","message":{"content":"Partial"}}]}"#),
            (.openai, #"{"choices":[{"finish_reason":"content_filter","message":{"content":"Partial"}}]}"#)
        ]
        for (provider, json) in fixtures {
            var config = PolishingConfiguration()
            config.provider = provider
            config.model = "fixture"
            let transport = LocalModelRequests(transport: { request, _ in
                (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
            let source = "Please keep the full sentence."
            let output = try await ProviderPolisher(configuration: config, key: "fixture", requests: transport)
                .polish(source, instructions: nil)
            #expect(output.usedFallback && output.text == source)
        }
    }

    @Test func modelListsFailuresAndDeadlinesKeepOriginalSpeech() async throws {
        for provider in [PolishingProvider.local, .openai, .anthropic, .custom] {
            var config = PolishingConfiguration(); config.provider = provider; config.model = "fixture"
            let isLocal = provider == .local
            let requests = LocalModelRequests(transport: { request, _ in
                #expect(request.httpMethod == "GET")
                let json = isLocal ? #"{"models":[{"name":"b"},{"name":"a"},{"name":"a"}]}"# : #"{"data":[{"id":"b"},{"id":"a"},{"id":"a"}]}"#
                return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
            #expect(try await ProviderPolisher(configuration: config, requests: requests).models() == ["a","b"])
        }
        var config = PolishingConfiguration(); config.provider = .openai; config.model = "fixture"
        for _ in 0..<20 {
            let requests = LocalModelRequests(transport: { request, _ in
                (Data("private provider error".utf8), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
            })
            let result = try await ProviderPolisher(configuration: config, requests: requests).polish("Keep these exact words", instructions: nil)
            #expect(result.usedFallback && result.text == "Keep these exact words")
        }
        let stalled = LocalModelRequests(transport: { _, _ in try await Task.sleep(for: .seconds(30)); throw CancellationError() })
        let start = ContinuousClock.now
        let result = try await ProviderPolisher(configuration: config, requests: stalled).polish("five or fewer words", instructions: nil)
        #expect(result.usedFallback && result.text == "five or fewer words")
        #expect(start.duration(to: .now) < .seconds(2))
    }
    @MainActor @Test func settingsSelectionUsesInjectedKeysAndPreservesOtherProviderModel() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var keys: [PolishingProvider: String] = [:]
        let model = NativeProviderSettingsModel(directory: root, readKey: { keys[$0] }, writeKey: { keys[$1] = $0 })
        await model.load(); #expect(model.loaded)
        await model.select(.openai)
        model.key = "fixture-key"; model.configuration.model = "fixture-model"
        #expect(await model.save())
        await model.select(.local)
        #expect(model.configuration.model == "qwen3:4b-instruct" && model.key.isEmpty)
        await model.select(.openai)
        #expect(model.key == "fixture-key" && model.configuration.model == "fixture-model")
        #expect(keys[.openai] == "fixture-key")
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILLO_PROVIDER_LOCAL_SOAK"] == "1"))
    func twentyConfiguredLocalRequestsKeepSyntheticContent() async throws {
        try await LocalPolisher.warmUp()
        var successes = 0
        for i in 0..<20 {
            let start = ContinuousClock.now
            let result = try await ProviderPolisher(configuration: PolishingConfiguration()).polish("the blue notebook is on the desk", instructions: "Polish this dictation. Return only the corrected text. Transcript: ${output}")
            #expect(result.text.lowercased().contains("notebook"))
            #expect(result.text.lowercased().contains("desk"))
            if !result.usedFallback { successes += 1 }
            print("Configured local polish \(i + 1): \(start.duration(to: .now)), fallback=\(result.usedFallback)")
        }
        #expect(successes > 0)
        print("Configured local cleanups: \(successes)/20")
    }
}
