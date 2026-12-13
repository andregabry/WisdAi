import AppKit
import Foundation
import LocalAuthentication
import Security

/// Only credentials explicitly entered into WisdAI are stored here. Provider CLI
/// credentials remain owned by their official clients and are never read by this app.
enum AccountKeychain {
    private static let service = "local.wisdai.provider-api-keys"
    static func save(_ key: String, accountID: UUID) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: accountID.uuidString]
        let data = Data(key.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CatalogError.keychain(status) }
    }
    static func read(accountID: UUID, allowInteraction: Bool = true) throws -> String {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: accountID.uuidString,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        if !allowInteraction {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw CatalogError.keychain(status)
        }
        return value
    }
    static func delete(accountID: UUID) throws {
        let status = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: accountID.uuidString] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CatalogError.keychain(status) }
    }

    // MARK: - Chaves de API de Provedores (Armazenamento Separado)
    static func saveProviderKey(_ key: String, provider: AIProvider) throws {
        let account = "provider-api-key-\(provider.rawValue)"
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account]
        let data = Data(key.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CatalogError.keychain(status) }
    }

    static func readProviderKey(provider: AIProvider, allowInteraction: Bool = true) -> String? {
        let account = "provider-api-key-\(provider.rawValue)"
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        if !allowInteraction {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    static func deleteProviderKey(provider: AIProvider) throws {
        let account = "provider-api-key-\(provider.rawValue)"
        let status = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: account] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CatalogError.keychain(status) }
    }

    // MARK: - Senhas de Contas de Agentes CLI
    static func saveAccountPassword(_ pass: String, accountID: UUID) throws {
        let account = "account-pass-\(accountID.uuidString)"
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account]
        let data = Data(pass.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CatalogError.keychain(status) }
    }

    static func readAccountPassword(accountID: UUID) -> String? {
        try? readLegacyAccountSecret(accountID: accountID)
    }

    private static func readLegacyAccountSecret(accountID: UUID) throws -> String {
        let account = "account-pass-\(accountID.uuidString)"
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw CatalogError.keychain(status)
        }
        return value
    }

    static func saveNVIDIAKey(_ key: String, accountID: UUID) throws {
        try save(NVIDIAConnectionCheck.validatedKey(key), accountID: accountID)
    }

    static func hasProfileKey(accountID: UUID) -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: accountID.uuidString]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    static func nvidiaAPIKey(accountID: UUID) throws -> String {
        do {
            return try read(accountID: accountID)
        } catch CatalogError.keychain(let status) where status == errSecItemNotFound {
            // Previous versions stored the NVIDIA key in the account's password entry.
        }
        if let key = readProviderKey(provider: .nvidia) { return key }
        if let key = try NVIDIASecretFile.read() { return key }
        do {
            let legacy = try readLegacyAccountSecret(accountID: accountID).trimmingCharacters(in: .whitespacesAndNewlines)
            if legacy.hasPrefix("nvapi-") { return legacy }
        } catch CatalogError.keychain(let status) where status == errSecItemNotFound { }
        throw NVIDIAConnectionCheck.Failure.missingKey
    }

    static func deleteAccountPassword(accountID: UUID) throws {
        let account = "account-pass-\(accountID.uuidString)"
        let status = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: account] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CatalogError.keychain(status) }
    }
}

enum NVIDIASecretFile {
    private static let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/nvidia/agent.env").path

    enum Failure: LocalizedError {
        case access, format
        var errorDescription: String? {
            switch self {
            case .access: return "O arquivo NVIDIA agent.env deve pertencer ao usuário atual, ser regular e ter acesso restrito ao proprietário."
            case .format: return "O arquivo NVIDIA agent.env deve conter uma única entrada NVIDIA_API_KEY válida."
            }
        }
    }

    static func read() throws -> String? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw Failure.access
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0,
              attributes.st_mode & S_IFMT == S_IFREG,
              attributes.st_uid == geteuid(), attributes.st_mode & 0o077 == 0,
              attributes.st_size <= 16_384 else { throw Failure.access }
        let data = try file.read(upToCount: 16_385) ?? Data()
        guard data.count <= 16_384, let value = String(data: data, encoding: .utf8) else { throw Failure.format }
        return try parse(value)
    }

    static func parse(_ value: String) throws -> String {
        let matches = value.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let pieces = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pieces.count == 2,
                  pieces[0].trimmingCharacters(in: .whitespaces) == "NVIDIA_API_KEY" else { return nil }
            return pieces[1].trimmingCharacters(in: .whitespaces)
        }
        guard matches.count == 1, var key = matches.first else { throw Failure.format }
        if key.count >= 2, let first = key.first, (first == "'" || first == "\u{22}"), key.last == first {
            key = String(key.dropFirst().dropLast())
        }
        guard let key = try? NVIDIAConnectionCheck.validatedKey(key) else { throw Failure.format }
        return key
    }
}

enum CatalogError: LocalizedError {
    case unsupported, missingKey, response(Int), invalid, keychain(OSStatus)
    var errorDescription: String? {
        switch self {
        case .unsupported: return "Este provedor ainda não possui descoberta de modelos integrada."
        case .missingKey: return "Informe a chave desta conta para consultar o catálogo oficial."
        case .response(let status): return "O provedor recusou a consulta de modelos (HTTP \(status))."
        case .invalid: return "O provedor retornou um catálogo inválido."
        case .keychain(errSecUserCanceled), .keychain(errSecAuthFailed), .keychain(errSecInteractionNotAllowed):
            return "O macOS não liberou a leitura da chave salva. Autorize o WisdAI no aviso do Chaves e repita o pedido."
        case .keychain: return "Não foi possível acessar a chave desta conta no Chaves do macOS."
        }
    }
}

/// Deliberately read-only: catalog discovery never submits an inference turn.
final class ProviderCatalogClient: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static func parseAntigravity(_ data: Data) throws -> [String] {
        guard let text = String(data: data, encoding: .utf8) else { throw CatalogError.invalid }
        let models = text.split(separator: "\n").compactMap { line -> String? in
            let columns = line.split(separator: "\t", maxSplits: 1)
            guard columns.count == 2 else { return nil }
            let id = String(columns[0])
            guard !["id", "model", "model_id", "name"].contains(id),
                  id.range(of: "^[a-z0-9][a-z0-9._/-]+$", options: .regularExpression) != nil else { return nil }
            return id
        }
        guard !models.isEmpty else { throw CatalogError.invalid }
        return Array(Set(models)).sorted()
    }

    static func antigravityModels() async throws -> [String] {
        try await Task.detached {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let locations = [home.appendingPathComponent(".local/bin/agy"), URL(fileURLWithPath: "/opt/homebrew/bin/agy"), URL(fileURLWithPath: "/usr/local/bin/agy")]
            guard let binary = locations.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { throw CatalogError.unsupported }
            let process = Process()
            process.executableURL = binary
            process.arguments = ["models"]
            process.currentDirectoryURL = home
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let pipe = Pipe(); process.standardOutput = pipe
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timeout)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit(); timeout.cancel()
            guard process.terminationStatus == 0 else { throw CatalogError.invalid }
            let parsed = try parseAntigravity(data)
            let geminiOnly = parsed.filter { AIProvider.gemini.ownsModel($0) }
            return geminiOnly.isEmpty ? parsed : geminiOnly
        }.value
    }

    static func endpoint(for provider: AIProvider) throws -> URL {
        switch provider {
        case .openai: return URL(string: "https://api.openai.com/v1/models")!
        case .deepseek: return URL(string: "https://api.deepseek.com/models")!
        case .nvidia: return URL(string: "https://integrate.api.nvidia.com/v1/models")!
        case .apinex: return URL(string: "https://api.apinex.bond/v1/models")!
        case .grok: return URL(string: "https://api.x.ai/v1/models")!
        case .kimi: return URL(string: "https://api.moonshot.cn/v1/models")!
        default: throw CatalogError.unsupported
        }
    }
    static func parse(_ data: Data) throws -> [String] {
        struct Model: Decodable { let id: String }
        struct Response: Decodable { let data: [Model] }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw CatalogError.invalid }
        return Array(Set(response.data.map(\.id).filter { !$0.isEmpty })).sorted()
    }
    func models(provider: AIProvider, key: String = "") async throws -> [String] {
        let token = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard provider == .nvidia || !token.isEmpty else { throw CatalogError.missingKey }
        var request = URLRequest(url: try Self.endpoint(for: provider))
        request.httpMethod = "GET"
        if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.timeoutInterval = 25
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CatalogError.response((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let models = try Self.parse(data)
        guard !models.isEmpty else { throw CatalogError.invalid }
        return models
    }

    /// Consulta leve e somente leitura para capturar cabeçalhos de taxa/limite em tempo real sem executar inferência.
    func probeQuotaHeaders(provider: AIProvider, key: String) async -> (statusCode: Int, headers: [AnyHashable: Any], models: [String]?)? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let url: URL
        var request: URLRequest
        if provider == .claude {
            url = URL(string: "https://api.anthropic.com/v1/models")!
            request = URLRequest(url: url)
            request.setValue(trimmed, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            guard let ep = try? Self.endpoint(for: provider) else { return nil }
            request = URLRequest(url: ep)
            request.setValue("Bearer " + trimmed, forHTTPHeaderField: "Authorization")
        }
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        let parsedModels = (200..<300).contains(http.statusCode) ? (try? Self.parse(data)) : nil
        return (http.statusCode, http.allHeaderFields, parsedModels)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Never forward a provider credential to a redirect target.
        completionHandler(nil)
    }
}

enum ProviderTextChatClient {
    static let outputLimits = [64, 128, 512, 1024, 4096]
    static let mistralLarge4 = "mistralai/mistral-large-4-1t-a52b"
    static let miniMaxFlash = "minimaxai/minimax-m3.1-flash"

    struct Completion {
        let text: String
        let reportedModel: String?
        var finishReason: String? = nil
        var outputTokens: Int? = nil
    }

    struct FreeQuota: Decodable {
        let allowed: Bool
        let tokens_remaining: Int?
        let resets_at_utc: String?

        var summary: String {
            var parts = [allowed ? "A APInex informa que a cota gratuita está habilitada." : "A APInex informa que a cota gratuita está indisponível."]
            if let tokens_remaining { parts.append("Tokens gratuitos restantes: \(tokens_remaining.formatted()).") }
            if let resets_at_utc { parts.append("Renovação informada: \(resets_at_utc).") }
            return parts.joined(separator: " ")
        }
    }

    struct ChatMessage: Encodable {
        let role: String
        let content: String
    }

    enum Failure: LocalizedError {
        case key, status(Int), freeRequestRejected(code: String?, quota: FreeQuota?), noText

        var errorDescription: String? {
            switch self {
            case .key: return "Informe uma chave APINex que comece com sk-apx."
            case .status(let status): return "A APINex retornou HTTP \(status)."
            case .freeRequestRejected(let code, let quota):
                return ["A APInex recusou o pedido gratuito (HTTP 402).",
                        code.map { "Código da APInex: \($0)." }, quota?.summary]
                    .compactMap { $0 }.joined(separator: " ")
            case .noText: return "A APINex não retornou uma resposta de texto."
            }
        }
    }

    static func validateKey(_ value: String) throws -> String {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("sk-apx"), key.count > 6,
              key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { throw Failure.key }
        return key
    }

    private static func diagnosticsCode(in data: Data) -> String? {
        struct ErrorResponse: Decodable {
            struct Body: Decodable { let code: String?; let type: String? }
            let error: Body
        }
        let error = try? JSONDecoder().decode(ErrorResponse.self, from: data).error
        return [error?.code, error?.type].compactMap { $0 }.first {
            $0.range(of: "^[a-zA-Z0-9_-]{1,60}$", options: .regularExpression) != nil
        }
    }

    private static func readFreeQuota(key: String, session: URLSession) async -> FreeQuota? {
        var request = URLRequest(url: URL(string: "https://api.apinex.bond/v1/subscription")!)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(FreeQuota.self, from: data)
    }

    static func complete(provider: AIProvider, model: String, messages: [ChatMessage], key: String, maxTokens: Int,
                         onProgress: (@MainActor (String, String?) -> Void)? = nil,
                         timeout: TimeInterval = 90) async throws -> Completion {
        struct Request: Encodable {
            let model: String
            let messages: [ChatMessage]
            let stream: Bool
            let max_tokens: Int
            let reasoning_effort: String?
        }
        struct Response: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
                let finish_reason: String?
            }
            struct Usage: Decodable { let completion_tokens: Int? }
            let choices: [Choice]
            let model: String?
            let usage: Usage?
        }

        guard provider.usesHostedTextChat else { throw CatalogError.unsupported }
        let nvidia = provider == .nvidia
        let token = try nvidia ? NVIDIAConnectionCheck.validatedKey(key) : validateKey(key)
        let host = nvidia ? "integrate.api.nvidia.com" : "api.apinex.bond"
        var request = URLRequest(url: URL(string: "https://\(host)/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = timeout
        let stream = nvidia && onProgress != nil
        let reasoningEffort = nvidia && (model == mistralLarge4 || model == miniMaxFlash) ? "low" : nil
        request.httpBody = try JSONEncoder().encode(Request(model: model, messages: messages, stream: stream,
                                                             max_tokens: maxTokens, reasoning_effort: reasoningEffort))
        if stream { request.setValue("text/event-stream", forHTTPHeaderField: "Accept") }
        if stream, let onProgress {
            return try await receiveNVIDIAStream(request, onProgress: onProgress)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration, delegate: ProviderCatalogClient(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if provider == .apinex && status == 402 && model.hasPrefix("free/") {
            let quota = await readFreeQuota(key: token, session: session)
            throw Failure.freeRequestRejected(code: diagnosticsCode(in: data), quota: quota)
        }
        guard (200..<300).contains(status) else {
            if nvidia { throw NVIDIAConnectionCheck.Failure.http(status) }
            throw Failure.status(status)
        }
        if nvidia && status != 200 { throw NVIDIAConnectionCheck.Failure.http(status) }
        let result = try? JSONDecoder().decode(Response.self, from: data)
        let choice = result?.choices.first
        guard let result, let choice,
              let content = choice.message.content,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if nvidia && choice?.finish_reason == "length" {
                throw NVIDIAConnectionCheck.Failure.tokenBudgetBeforeText
            }
            if nvidia { throw NVIDIAConnectionCheck.Failure.emptyCompletion }
            throw Failure.noText
        }
        return Completion(text: content, reportedModel: sanitizedModel(result.model),
                          finishReason: choice.finish_reason, outputTokens: result.usage?.completion_tokens)
    }

    private static func sanitizedModel(_ model: String?) -> String? {
        model.flatMap { $0.range(of: "^[a-zA-Z0-9_./:@-]{1,160}$", options: .regularExpression) != nil ? $0 : nil }
    }

    private final class NVIDIAStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let chunks: AsyncThrowingStream<Data, Error>.Continuation

        init(_ chunks: AsyncThrowingStream<Data, Error>.Continuation) {
            self.chunks = chunks
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                chunks.finish(throwing: NVIDIAConnectionCheck.Failure.http(status))
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            chunks.yield(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            chunks.finish(throwing: error)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private struct NVIDIAStreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable { let content: String? }
            let delta: Delta?
            let finish_reason: String?
        }
        struct ProviderError: Decodable { let message: String? }
        let model: String?
        let choices: [Choice]?
        let error: ProviderError?
    }

    private static func receiveNVIDIAStream(_ request: URLRequest,
                                            onProgress: @MainActor (String, String?) -> Void) async throws -> Completion {
        let (chunks, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 120
        let session = URLSession(configuration: configuration, delegate: NVIDIAStreamDelegate(continuation), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            task.resume()
            var buffered = Data()
            var result = ""
            var model: String?
            var finished = false
            let decoder = JSONDecoder()
            let clock = ContinuousClock()
            var lastDelivery = clock.now
            stream: for try await data in chunks {
                try Task.checkCancellation()
                buffered.append(data)
                while let newline = buffered.firstIndex(of: 10) {
                    let line = String(decoding: buffered[..<newline], as: UTF8.self)
                    buffered.removeSubrange(...newline)
                    guard line.hasPrefix("data:") else { continue }
                    let payload = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
                    if payload == "[DONE]" {
                        finished = true
                        break stream
                    }
                    guard let chunk = try? decoder.decode(NVIDIAStreamChunk.self, from: Data(payload.utf8)),
                          chunk.error == nil else { throw NVIDIAConnectionCheck.Failure.streamInterrupted }
                    if let reported = chunk.model { model = sanitizedModel(reported) }
                    guard let choice = chunk.choices?.first else { continue }
                    if choice.finish_reason != nil { finished = true }
                    guard let text = choice.delta?.content, !text.isEmpty else { continue }
                    let firstText = result.isEmpty
                    result += text
                    if firstText || lastDelivery.duration(to: clock.now) >= .milliseconds(90) {
                        await onProgress(result, model)
                        lastDelivery = clock.now
                    }
                }
                guard buffered.count < 1_048_576 else { throw NVIDIAConnectionCheck.Failure.streamInterrupted }
            }
            try Task.checkCancellation()
            guard finished else { throw NVIDIAConnectionCheck.Failure.streamInterrupted }
            guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NVIDIAConnectionCheck.Failure.emptyCompletion
            }
            return Completion(text: result, reportedModel: model)
        } onCancel: {
            task.cancel()
            session.invalidateAndCancel()
        }
    }

}

enum NVIDIAConnectionCheck {
    enum Failure: LocalizedError {
        case missingKey, invalidKey, http(Int), emptyCompletion, tokenBudgetBeforeText, streamInterrupted

        var errorDescription: String? {
            switch self {
            case .missingKey: return "Salve a chave de API no perfil NVIDIA do WisdAI ou configure o arquivo local agent.env."
            case .invalidKey: return "Informe uma chave de API NVIDIA que comece com nvapi-."
            case .http(401): return "A NVIDIA recusou a chave de API (HTTP 401)."
            case .http(403): return "A chave da NVIDIA não tem acesso a este modelo (HTTP 403)."
            case .http(402): return "A conta NVIDIA não tem créditos disponíveis (HTTP 402)."
            case .http(404): return "O modelo está indisponível para esta conta ou endpoint (HTTP 404)."
            case .http(429): return "A NVIDIA informou um limite de uso (HTTP 429)."
            case .http(let status): return "A NVIDIA retornou HTTP \(status) na geração."
            case .emptyCompletion: return "A NVIDIA aceitou o pedido, mas não retornou texto de resposta."
            case .tokenBudgetBeforeText: return "O modelo atingiu o limite de tokens antes de gerar texto visível."
            case .streamInterrupted: return "A NVIDIA encerrou a transmissão antes de confirmar a conclusão."
            }
        }
    }

    static func validatedKey(_ key: String) throws -> String {
        let token = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("nvapi-") && token.count > 6,
              token.range(of: "^nvapi-[a-zA-Z0-9_-]+$", options: .regularExpression) != nil else { throw Failure.invalidKey }
        return token
    }

    static func verify(model: String, key: String) async throws {
        _ = try await ProviderTextChatClient.complete(provider: .nvidia, model: model,
            messages: [.init(role: "user", content: "Reply with just the word OK.")], key: key, maxTokens: 256)
    }
}

// MARK: - Autenticador Real de Agentes CLI por Usuário e Senha

public struct AgentAuthResult {
    public let models: [String]
    public let cliPath: String?
    public let sessionLabel: String
}

public enum AgentAuthError: LocalizedError {
    case emptyCredentials
    case invalidCredentials(String)
    case cliNotFound(String)
    case cliExecutionFailed(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .emptyCredentials:
            return "Informe o usuário/e-mail e a senha para autenticar a conta."
        case .invalidCredentials(let details):
            return "Falha na autenticação: credenciais recusadas (\(details)). Verifique o usuário e a senha."
        case .cliNotFound(let name):
            return "CLI do agente '\(name)' não foi encontrada no sistema. Instale o agente ou execute pelo instalador."
        case .cliExecutionFailed(let details):
            return "O CLI do agente encerrou com erro: \(details)"
        case .networkError(let msg):
            return "Erro de conexão ao autenticar conta: \(msg)"
        }
    }
}

public enum AgentCLIAuthenticator {
    private static let claudeEnvironmentOverrides = [
        "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN",
        "ANTHROPIC_BASE_URL", "ANTHROPIC_CUSTOM_HEADERS", "ANTHROPIC_PROFILE",
        "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
        "CLAUDE_CODE_USE_MANTLE", "CLAUDE_CONFIG_DIR"
    ]

    static func claudeEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for key in claudeEnvironmentOverrides { env.removeValue(forKey: key) }
        return env
    }

    @MainActor
    static func openClaudeLogin() async throws {
        guard let cli = locateCLI(for: .claude) else { throw AgentAuthError.cliNotFound("Claude Code") }
        let workspace = NSWorkspace.shared
        guard let terminal = workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            throw AgentAuthError.cliExecutionFailed("O Terminal do macOS não foi encontrado.")
        }
        let command = FileManager.default.temporaryDirectory
            .appendingPathComponent("WisdAI-Claude-\(UUID().uuidString).command")
        let escapedPath = cli.replacingOccurrences(of: "'", with: "'\\''")
        let unset = claudeEnvironmentOverrides.joined(separator: " ")
        let script = """
        #!/bin/sh
        /bin/rm -f -- "$0"
        cd "$HOME" || exit 1
        unset \(unset) BROWSER
        exec '\(escapedPath)' --setting-sources "" auth login --claudeai
        """
        try Data(script.utf8).write(to: command, options: .withoutOverwriting)
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
            _ = try await workspace.open([command], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        } catch {
            try? FileManager.default.removeItem(at: command)
            throw error
        }
    }

    static func hasClaudeSubscriptionSession(at path: String) async -> Bool {
        await Task.detached {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
            process.environment = claudeEnvironment()
            process.arguments = ["--setting-sources", "", "auth", "status", "--json"]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return false }
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let status = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any] else { return false }
            let method = (status["authMethod"] as? String)?.lowercased()
            return status["loggedIn"] as? Bool == true && status["apiProvider"] as? String == "firstParty"
                && ["claude.ai", "claudeai"].contains(method ?? "")
        }.value
    }

    /// Localiza o caminho real do executável da CLI no sistema
    public static func locateCLI(for provider: AIProvider) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths: [String]
        switch provider {
        case .openai:
            paths = ["/usr/local/bin/codex", "/opt/homebrew/bin/codex", home.appendingPathComponent(".local/bin/codex").path]
        case .gemini:
            paths = [home.appendingPathComponent(".local/bin/agy").path, "/usr/local/bin/agy", "/opt/homebrew/bin/agy"]
        case .claude:
            paths = ["/usr/local/bin/claude", "/opt/homebrew/bin/claude", home.appendingPathComponent(".local/bin/claude").path]
        default:
            paths = ["/usr/local/bin/\(provider.cliName)", "/opt/homebrew/bin/\(provider.cliName)", home.appendingPathComponent(".local/bin/\(provider.cliName)").path]
        }
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Autentica de VERDADE a conta no agente CLI ou servidor oficial com usuário e senha
    public static func authenticate(
        provider: AIProvider,
        user: String,
        password: String,
        accountID: UUID
    ) async throws -> AgentAuthResult {
        if provider == .claude {
            guard let cli = locateCLI(for: .claude) else { throw AgentAuthError.cliNotFound("Claude Code") }
            guard await hasClaudeSubscriptionSession(at: cli) else {
                throw AgentAuthError.cliExecutionFailed("Conclua o login na página oficial aberta pelo Claude Code e verifique a sessão novamente.")
            }
            return AgentAuthResult(models: AIProvider.claude.defaultModels, cliPath: cli, sessionLabel: "Sessão oficial do Claude Code confirmada")
        }
        let trimmedUser = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPass = password.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedUser.isEmpty, !trimmedPass.isEmpty else {
            throw AgentAuthError.emptyCredentials
        }

        // Salva a senha no macOS Keychain
        try AccountKeychain.saveAccountPassword(trimmedPass, accountID: accountID)

        let cliPath = locateCLI(for: provider)

        switch provider {
        case .openai:
            return try await authenticateOpenAI(user: trimmedUser, password: trimmedPass, cliPath: cliPath, accountID: accountID)
        case .gemini:
            return try await authenticateGemini(user: trimmedUser, password: trimmedPass, cliPath: cliPath, accountID: accountID)
        default:
            return try await authenticateGenericProvider(provider: provider, user: trimmedUser, password: trimmedPass, cliPath: cliPath)
        }
    }

    private static func authenticateOpenAI(user: String, password: String, cliPath: String?, accountID: UUID) async throws -> AgentAuthResult {
        if let cli = cliPath {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = ["login", "status"]
            let pipe = Pipe(); process.standardOutput = pipe; process.standardError = pipe
            try? process.run()
            process.waitUntilExit()
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            if process.terminationStatus == 0 && output.contains("Logged in") {
                let models = AIProvider.openai.defaultModels
                return AgentAuthResult(models: models, cliPath: cli, sessionLabel: "CLI codex autenticado (\(user))")
            }
        }

        let client = ProviderCatalogClient()
        do {
            let models = try await client.models(provider: .openai, key: password)
            return AgentAuthResult(models: models, cliPath: cliPath, sessionLabel: "Sessão verificada (\(user))")
        } catch CatalogError.response(let code) {
            throw AgentAuthError.invalidCredentials("HTTP \(code) - Credenciais OpenAI recusadas pelo servidor")
        } catch {
            throw AgentAuthError.invalidCredentials(error.localizedDescription)
        }
    }

    private static func authenticateGemini(user: String, password: String, cliPath: String?, accountID: UUID) async throws -> AgentAuthResult {
        if let cli = cliPath {
            do {
                let models = try await ProviderCatalogClient.antigravityModels()
                guard !models.isEmpty else { throw AgentAuthError.invalidCredentials("Nenhum modelo retornado pela CLI Antigravity") }
                return AgentAuthResult(models: models, cliPath: cli, sessionLabel: "Antigravity CLI autenticado (\(user))")
            } catch {
                throw AgentAuthError.cliExecutionFailed("Falha ao autenticar agy: \(error.localizedDescription)")
            }
        }
        throw AgentAuthError.cliNotFound("agy (Antigravity CLI)")
    }

    private static func authenticateGenericProvider(provider: AIProvider, user: String, password: String, cliPath: String?) async throws -> AgentAuthResult {
        let client = ProviderCatalogClient()
        do {
            let models = try await client.models(provider: provider, key: password)
            guard !models.isEmpty else {
                throw AgentAuthError.invalidCredentials("O provedor \(provider.displayName) não retornou modelos com essas credenciais")
            }
            return AgentAuthResult(models: models, cliPath: cliPath, sessionLabel: "\(provider.displayName) autenticado (\(user))")
        } catch CatalogError.response(let code) {
            throw AgentAuthError.invalidCredentials("HTTP \(code) - Credenciais do provedor \(provider.displayName) recusadas")
        } catch {
            throw AgentAuthError.networkError(error.localizedDescription)
        }
    }
}
