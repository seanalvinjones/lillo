import Foundation
import Security
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum PolishingProvider: String, Codable, CaseIterable, Sendable {
    case local = "ollama_qwen", openai, zai, openrouter, anthropic, groq, cerebras
    case apple = "apple_intelligence", bedrock = "bedrock_mantle", custom
    public var label: String {
        switch self {
        case .local: "Local Qwen 3"
        case .openai: "OpenAI"
        case .zai: "Z.AI"
        case .openrouter: "OpenRouter"
        case .anthropic: "Anthropic"
        case .groq: "Groq"
        case .cerebras: "Cerebras"
        case .apple: "Apple Intelligence"
        case .bedrock: "AWS Bedrock (Mantle)"
        case .custom: "Custom"
        }
    }
    public var baseURL: String {
        switch self {
        case .local: "http://127.0.0.1:11434"
        case .openai: "https://api.openai.com/v1"
        case .zai: "https://api.z.ai/api/paas/v4"
        case .openrouter: "https://openrouter.ai/api/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        case .groq: "https://api.groq.com/openai/v1"
        case .cerebras: "https://api.cerebras.ai/v1"
        case .bedrock: "https://bedrock-mantle.us-east-1.api.aws/v1"
        case .custom: "http://localhost:11434/v1"
        case .apple: ""
        }
    }
}

public struct PolishingConfiguration: Codable, Equatable, Sendable {
    public var provider: PolishingProvider = .local
    public var models: [String: String] = [PolishingProvider.local.rawValue: "qwen3:4b-instruct"]
    public var customURL = PolishingProvider.custom.baseURL
    public init() {}
    public var model: String {
        get { models[provider.rawValue] ?? "" }
        set { models[provider.rawValue] = newValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    public var baseURL: String { provider == .custom ? customURL : provider.baseURL }
    public func endpoint(_ path: String) throws -> URL {
        guard var parts = URLComponents(string: baseURL), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.scheme == "https" || (parts.scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)) else {
            throw PolishingProviderError("Use an HTTPS endpoint, or HTTP on localhost.")
        }
        parts.path = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        parts.path = "/" + ([parts.path, path].filter { !$0.isEmpty }).joined(separator: "/")
        guard let url = parts.url else { throw PolishingProviderError("The provider endpoint is invalid.") }
        return url
    }
}

public struct PolishingProviderError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public actor PolishingConfigurationStore {
    private static let lock = NSLock()
    private let directory: URL
    private var file: URL { directory.appendingPathComponent("native-preferences/polishing-provider.json") }
    public init(directory: URL = LibraryStore.productionDirectory) { self.directory = directory }
    public func load() throws -> PolishingConfiguration {
        if FileManager.default.fileExists(atPath: file.path) {
            return try JSONDecoder().decode(PolishingConfiguration.self, from: Data(contentsOf: file))
        }
        var result = PolishingConfiguration()
        let source = directory.appendingPathComponent("settings_store.json")
        guard FileManager.default.fileExists(atPath: source.path) else { return result }
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any]
        guard let object else { throw CocoaError(.fileReadCorruptFile) }
        let settings = object["settings"] as? [String: Any] ?? object
        if let id = settings["post_process_provider_id"] as? String, let provider = PolishingProvider(rawValue: id) { result.provider = provider }
        if let models = settings["post_process_models"] as? [String: String] { result.models.merge(models) { _, imported in imported } }
        if let providers = settings["post_process_providers"] as? [[String: Any]],
           let custom = providers.first(where: { $0["id"] as? String == "custom" }), let url = custom["base_url"] as? String { result.customURL = url }
        return result
    }
    public func save(_ value: PolishingConfiguration, expected: PolishingConfiguration) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard try load() == expected else { throw PolishingProviderError("Polishing settings changed elsewhere. Reload before saving.") }
        if value.provider != .apple { _ = try value.endpoint("") }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let handle = try FileHandle(forWritingTo: file); defer { try? handle.close() }; try handle.synchronize()
    }
    /// Compatibility read only. New keys are stored in Keychain, never this JSON.
    public func legacyKey(for provider: PolishingProvider) throws -> String {
        let source = directory.appendingPathComponent("settings_store.json")
        guard FileManager.default.fileExists(atPath: source.path) else { return "" }
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any]
        let settings = object?["settings"] as? [String: Any] ?? object ?? [:]
        return (settings["post_process_api_keys"] as? [String: String])?[provider.rawValue] ?? ""
    }
}

public enum PolishingCredentials {
    private static func query(_ provider: PolishingProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "ca.theliminals.lillo.portfolio.polishing", kSecAttrAccount as String: provider.rawValue]
    }
    public static func read(_ provider: PolishingProvider) throws -> String? {
        var query = query(provider); query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw PolishingProviderError("The provider key could not be read from Keychain.")
        }
        return value
    }
    public static func write(_ value: String, provider: PolishingProvider) throws {
        let query = query(provider), data = Data(value.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query; item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw PolishingProviderError("The provider key could not be saved to Keychain.") }
    }
}

final class NoProviderRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}

public struct ProviderPolisher: Sendable {
    public static let session = URLSession(configuration: .ephemeral, delegate: NoProviderRedirects(), delegateQueue: nil)
    public let configuration: PolishingConfiguration
    private let key: String
    private let session: URLSession
    private let requests: LocalModelRequests
    public init(configuration: PolishingConfiguration, key: String = "", session: URLSession = Self.session, requests: LocalModelRequests = .shared) {
        self.configuration = configuration; self.key = key; self.session = session; self.requests = requests
    }
    private func request(_ path: String) throws -> URLRequest {
        var request = URLRequest(url: try configuration.endpoint(path)); request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty {
            if configuration.provider == .anthropic { request.setValue(key, forHTTPHeaderField: "x-api-key") }
            else { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        }
        if configuration.provider == .anthropic { request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        return request
    }
    private func send(_ request: URLRequest, kind: LocalModelRequests.Kind) async throws -> Data {
        let (data, response) = try await requests.send(request, session: session, kind: kind)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw PolishingProviderError("The provider request failed. Check the endpoint, model and API key.")
        }
        return data
    }
    public func models() async throws -> [String] {
        if configuration.provider == .apple { return [] }
        let data = try await send(request(configuration.provider == .local ? "api/tags" : "models"), kind: .background)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let items = object?[configuration.provider == .local ? "models" : "data"] as? [[String: Any]] ?? []
        return Array(Set(items.compactMap { $0[configuration.provider == .local ? "name" : "id"] as? String })).sorted()
    }
    public func polish(_ input: String, instructions: String?) async throws -> PolishResult {
        try await LocalPolisher(generate: { input in try await generate(input, instructions: instructions) }).polish(input)
    }
    public func generate(_ input: String, instructions: String?) async throws -> String {
        let (system, user) = PolishingPrompt.messages(for: input, instructions: instructions)
        if configuration.provider == .apple {
            #if canImport(FoundationModels)
            return try await ApplePolishingGeneration.shared.generate(system: system, user: user)
            #else
            throw PolishingProviderError("Apple Intelligence requires a build with the macOS Foundation Models framework.")
            #endif
        }
        guard !configuration.model.isEmpty else { throw PolishingProviderError("Choose a polishing model first.") }
        let local = configuration.provider == .local, anthropic = configuration.provider == .anthropic
        var request = try request(local ? "api/generate" : (anthropic ? "messages" : "chat/completions"))
        request.httpMethod = "POST"
        var body: [String: Any] = ["model": configuration.model, "stream": false]
        if local {
            body.merge(["system": system, "prompt": user, "think": false, "keep_alive": LocalPolisher.keepAlive, "options": try LocalPolisher.options(system: system, input: user)]) { _, new in new }
        } else if anthropic {
            body["system"] = system; body["max_tokens"] = 4096
            body["messages"] = [["role": "user", "content": user]]
        } else { body["messages"] = [["role": "system", "content": system], ["role": "user", "content": user]] }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let object = try JSONSerialization.jsonObject(with: await send(request, kind: .polishing)) as? [String: Any]
        // A successful HTTP response can contain only the first part of a dictation.
        let choices = object?["choices"] as? [[String: Any]]
        if object?["done_reason"] as? String == "length"
            || object?["stop_reason"] as? String == "max_tokens"
            || choices?.first?["finish_reason"] as? String == "length" {
            throw URLError(.dataLengthExceedsMaximum)
        }
        if choices?.first?["finish_reason"] as? String == "content_filter" {
            throw PolishingProviderError("The provider left out part of the text.")
        }
        if local, let text = object?["response"] as? String { return text }
        if anthropic, let content = object?["content"] as? [[String: Any]] { return content.compactMap { $0["text"] as? String }.joined() }
        if let message = choices?.first?["message"] as? [String: Any], let text = message["content"] as? String { return text }
        throw PolishingProviderError("The provider returned no usable text.")
    }
}

#if canImport(FoundationModels)
/// Deadline cancellation never admits a second on-device generation while an
/// earlier Foundation Models request is still unwinding.
private actor ApplePolishingGeneration {
    static let shared = ApplePolishingGeneration()
    private var busy = false
    func generate(system: String, user: String) async throws -> String {
        try Task.checkCancellation()
        guard !busy else { throw LocalModelRequests.Busy() }
        busy = true; defer { busy = false }
        guard SystemLanguageModel.default.isAvailable else { throw PolishingProviderError("Apple Intelligence is unavailable. Enable it in System Settings.") }
        let session = LanguageModelSession(instructions: system)
        let result = try await session.respond(to: user).content
        try Task.checkCancellation()
        return result
    }
}
#endif
