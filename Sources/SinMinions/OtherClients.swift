import Foundation
import SinMinionsCore

/// Общий HTTPS-транспорт для провайдеров с обычной системной проверкой сертификатов.
enum HTTPTransport {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // Модели с размышлением отвечают долго, но соединение не простаивает.
        configuration.timeoutIntervalForRequest = 180
        return URLSession(configuration: configuration)
    }()

    static func perform(_ request: URLRequest, service: String) async throws -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw LLMError.invalidResponse }
            return (data, http.statusCode)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw LLMError.network(describe(error, service: service))
        }
    }

    /// Стриминговый запрос: строки тела ответа отдаются в `onLine` по мере поступления.
    /// Собранное тело возвращается вместе с кодом ответа — на случай ошибки сервера.
    static func performStreaming(
        _ request: URLRequest, service: String, onLine: @escaping @Sendable (String) -> Void
    ) async throws -> (Data, Int) {
        do {
            let (stream, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw LLMError.invalidResponse }
            var body = Data()
            for try await line in stream.lines {
                onLine(line)
                body += Data((line + "\n").utf8)
            }
            return (body, http.statusCode)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw LLMError.network(describe(error, service: service))
        }
    }

    private static func describe(_ error: URLError, service: String) -> String {
        let suffix = trf(" (код %@)", "\(error.code.rawValue)")
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost: return tr("Нет подключения к сети") + suffix
        case .timedOut: return tr("Сервер не ответил вовремя") + suffix
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return trf("Не удалось связаться с сервером %@", "\(service)") + suffix
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return trf("Не удалось установить защищённое соединение с %@", "\(service)") + suffix
        default: return error.localizedDescription + suffix
        }
    }

    /// «моделей: 12» из списка моделей `{"data": [...]}`.
    static func modelCount(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["data"] as? [Any] else { return nil }
        return trf("моделей: %@", "\(items.count)")
    }
}

/// Клиент Claude: родной Messages API Anthropic.
actor AnthropicClient {
    func send(
        _ messages: [ChatMessage], key: String, model: String,
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> LLMReply {
        let request = AnthropicAPI.chatRequest(
            key: key, model: model, messages: ChatHistory.trimmed(messages), stream: true
        )
        let parser = ChatStreamParser(.anthropic)
        let (data, status) = try await HTTPTransport.performStreaming(request, service: "Claude") { [parser] line in
            for piece in parser.feed(line: line) { onDelta(piece) }
        }
        parser.finish()
        guard (200..<300).contains(status) else {
            throw LLMError.http(status, LLMResponse.errorDetail(data), .direct)
        }
        if let message = parser.errorMessage { throw LLMError.network(message) }
        if parser.finishReason == "refusal" { throw LLMError.refused }
        let text = parser.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw LLMError.emptyAnswer }
        return LLMReply(text: text, usage: parser.usage)
    }

    /// Проверка ключа: список моделей. Строка — что показать рядом с «работает».
    func check(key: String) async throws -> String? {
        let (data, status) = try await HTTPTransport.perform(AnthropicAPI.modelsRequest(key: key), service: "Claude")
        guard status == 200 else { throw LLMError.http(status, LLMResponse.errorDetail(data), .direct) }
        return HTTPTransport.modelCount(data)
    }
}

/// Клиент GPT (OpenAI), Grok (xAI) и Gemini (Google): общий формат chat completions.
actor OpenAICompatibleClient {
    private let provider: LLMProvider

    init(provider: LLMProvider) {
        self.provider = provider
    }

    func send(
        _ messages: [ChatMessage], key: String, model: String,
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> LLMReply {
        guard let request = OpenAICompatibleAPI.chatRequest(
            provider: provider, key: key, model: model, messages: ChatHistory.trimmed(messages), stream: true
        ) else { throw LLMError.invalidResponse }
        let parser = ChatStreamParser(.openAI)
        let (data, status) = try await HTTPTransport.performStreaming(request, service: provider.title) { [parser] line in
            for piece in parser.feed(line: line) { onDelta(piece) }
        }
        parser.finish()
        guard (200..<300).contains(status) else {
            throw LLMError.http(status, LLMResponse.errorDetail(data), .direct)
        }
        let text = parser.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw LLMError.emptyAnswer }
        return LLMReply(text: text, usage: parser.usage)
    }

    func check(key: String) async throws -> String? {
        guard let request = OpenAICompatibleAPI.modelsRequest(provider: provider, key: key) else {
            throw LLMError.invalidResponse
        }
        let (data, status) = try await HTTPTransport.perform(request, service: provider.title)
        guard status == 200 else { throw LLMError.http(status, LLMResponse.errorDetail(data), .direct) }
        return HTTPTransport.modelCount(data)
    }
    /// Только GLM: остаток на счёте — finance-эндпоинт Zhipu.
    func limits(key: String) async throws -> String? {
        guard provider == .glm else { return nil }
        let (data, status) = try await HTTPTransport.perform(GLMAPI.balanceRequest(key: key), service: "GLM")
        guard status == 200 else { throw LLMError.http(status, LLMResponse.errorDetail(data), .direct) }
        return GLMAPI.parseBalance(data)
    }
}
