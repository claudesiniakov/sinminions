import Foundation
import SinMinionsCore

/// Клиент DeepSeek: обычный HTTPS через общий транспорт (`HTTPTransport`) с системной проверкой сертификатов.
actor DeepSeekClient {
    func send(
        _ messages: [ChatMessage], key: String, model: String,
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> LLMReply {
        let request = DeepSeekAPI.chatRequest(
            key: key, model: model, messages: ChatHistory.trimmed(messages), stream: true
        )
        let parser = ChatStreamParser(.openAI)
        let (data, status) = try await HTTPTransport.performStreaming(request, service: "DeepSeek") { [parser] line in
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

    /// Проверка ключа: запрашивает баланс. Строка — что показать рядом с «работает».
    func check(key: String) async throws -> String? {
        let (data, status) = try await perform(DeepSeekAPI.balanceRequest(key: key))
        guard status == 200 else { throw LLMError.http(status, LLMResponse.errorDetail(data), .direct) }
        return DeepSeekAPI.parseBalance(data)
    }

    /// Остаток на счёте: «110.00 CNY»; nil — в ответе нет данных.
    func limits(key: String) async throws -> String? {
        let (data, status) = try await perform(DeepSeekAPI.balanceRequest(key: key))
        guard status == 200 else { throw LLMError.http(status, LLMResponse.errorDetail(data), .direct) }
        return DeepSeekAPI.balanceSummary(data)
    }

    private func perform(_ request: URLRequest) async throws -> (Data, Int) {
        try await HTTPTransport.perform(request, service: "DeepSeek")
    }
}
