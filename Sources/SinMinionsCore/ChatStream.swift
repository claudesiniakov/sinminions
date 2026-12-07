import Foundation

/// Копит байты потока и отдаёт полные строки, включая пустые.
///
/// `URLSession.AsyncBytes.lines` пустые строки не отдаёт, а события SSE разделяются
/// именно пустой строкой — без этого делителя события не спускаются вовсе.
/// `\r` перед `\n` (и разрезанный между кусками) обрезается; незавершённая строка
/// выходит из finish().
public struct SSELineSplitter {
    private var pending = Data()

    public init() {}

    /// Очередной байт потока; возвращает строку, если байт закрыл переводом строки.
    public mutating func feed(_ byte: UInt8) -> [String] {
        if byte == 0x0A {
            var line = pending
            pending.removeAll(keepingCapacity: true)
            if line.last == 0x0D { line.removeLast() }
            // Многобайтовый символ не может пересекать 0x0A: строка цельная.
            return [String(decoding: line, as: UTF8.self)]
        }
        pending.append(byte)
        return []
    }

    /// Конец потока: недостроенная строка без перевода строки.
    public mutating func finish() -> [String] {
        guard !pending.isEmpty else { return [] }
        let line = String(decoding: pending, as: UTF8.self)
        pending.removeAll(keepingCapacity: true)
        return [line]
    }
}

/// Парсер потока ответа нейросети (SSE, «text/event-stream»).
///
/// Транспорт (URLSession или curl) отдаёт строки без переводов строки; парсер собирает
/// из них события, вытаскивает куски текста и расход токенов. Один экземпляр — на один запрос.
/// Формат OpenAI покрывает GigaChat, DeepSeek, GPT, Grok и Gemini; Anthropic шлёт свои события.
public final class ChatStreamParser {
    public enum Format { case openAI, anthropic }

    /// Все вытащенные из потока куски, склеенные по порядку; без обрамляющих пробелов.
    public private(set) var content = ""
    /// Расход токенов: последний чанк с полем `usage` выигрывает.
    public private(set) var usage: TokenUsage?
    /// `finish_reason` / `stop_reason` из потока; nil — поток оборвался или поле не пришло.
    public private(set) var finishReason: String?
    /// Текст события `error` (Anthropic шлёт ошибки и посреди потока).
    public private(set) var errorMessage: String?
    /// Поток дошёл до конца (`[DONE]` или `message_stop`).
    public private(set) var finished = false

    private let format: Format
    private var event = ""
    private var data: [String] = []

    public init(_ format: Format) {
        self.format = format
    }

    /// Очередная строка потока (без «\n»); пустая строка закрывает событие.
    /// Возвращает куски текста, которые появились после закрытия события.
    @discardableResult
    public func feed(line rawLine: String) -> [String] {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        if line.isEmpty {
            let deltas = process(event: event, data: data.joined(separator: "\n"))
            event = ""
            data = []
            return deltas
        }
        // Строки-комментарии (":" в начале) и поля без значения пропускаем.
        guard let colon = line.firstIndex(of: ":") else { return [] }
        let field = String(line[..<colon])
        // По спецификации SSE после двоеточия допускается один необязательный пробел.
        var value = String(line[line.index(after: colon)...])
        if value.hasPrefix(" ") { value.removeFirst() }
        switch field {
        case "event": event = value
        case "data": data.append(value)
        default: break
        }
        return []
    }

    /// Конец потока без завершающей пустой строки: закрывает недостроенное событие.
    @discardableResult
    public func finish() -> [String] {
        guard !event.isEmpty || !data.isEmpty else { return [] }
        let deltas = process(event: event, data: data.joined(separator: "\n"))
        event = ""
        data = []
        return deltas
    }

    private func process(event name: String, data text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        switch format {
        case .openAI: return processOpenAI(text)
        case .anthropic: return processAnthropic(name: name, data: text)
        }
    }

    private func processOpenAI(_ text: String) -> [String] {
        if text == "[DONE]" {
            finished = true
            return []
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return [] }
        if let usageJSON = json["usage"] as? [String: Any] {
            usage = TokenUsage.parse(usageJSON) ?? usage
        }
        guard let choices = json["choices"] as? [[String: Any]], let choice = choices.first else { return [] }
        if let reason = choice["finish_reason"] as? String { finishReason = reason }
        guard let delta = choice["delta"] as? [String: Any], let piece = delta["content"] as? String, !piece.isEmpty else { return [] }
        content += piece
        return [piece]
    }

    private func processAnthropic(name: String, data text: String) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return [] }
        switch name {
        case "content_block_delta":
            guard let delta = json["delta"] as? [String: Any],
                  (delta["type"] as? String) == "text_delta",
                  let piece = delta["text"] as? String, !piece.isEmpty else { return [] }
            content += piece
            return [piece]
        case "message_start":
            if let message = json["message"] as? [String: Any], let usageJSON = message["usage"] as? [String: Any] {
                usage = TokenUsage.parse(usageJSON) ?? usage
            }
            return []
        case "message_delta":
            if let usageJSON = json["usage"] as? [String: Any] {
                // usage у message_delta — только output_tokens: входной расход оставляем прежним.
                let input = usage?.input ?? 0
                if let output = usageJSON["output_tokens"] as? NSNumber {
                    usage = TokenUsage(input: input, output: output.intValue)
                }
            }
            if let delta = json["delta"] as? [String: Any], let reason = delta["stop_reason"] as? String {
                finishReason = reason
            }
            return []
        case "message_stop":
            finished = true
            return []
        case "error":
            if let error = json["error"] as? [String: Any], let message = error["message"] as? String, !message.isEmpty {
                errorMessage = message
            }
            return []
        default:
            return []
        }
    }
}

/// Заметки к релизу в виде, пригодном для пузыря и настроек.
public enum ReleaseNotes {
    /// Markdown → читаемый текст: заголовки без решёток, списки с «•», жирный и код
    /// без звёздочек и кавычек, ссылки без адресов, пустые строки схлопываются.
    public static func plain(from markdown: String) -> String {
        var lines: [String] = []
        var previousEmpty = true
        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if !previousEmpty, !lines.isEmpty { lines.append("") }
                previousEmpty = true
                continue
            }
            previousEmpty = false
            // Заголовок: «### Заголовок» → «Заголовок».
            while line.hasPrefix("#") { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            // Пункт списка: «- текст», «* текст» → «• текст».
            if line.hasPrefix("-") || line.hasPrefix("*") {
                let rest = line.dropFirst().trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { line = "• " + rest }
            }
            line = line.replacingOccurrences(of: "**", with: "")
            line = line.replacingOccurrences(of: "`", with: "")
            // [текст](адрес) → текст.
            while let open = line.firstIndex(of: "["), let close = line.firstIndex(of: "]"),
                  close > open, line.index(after: close) < line.endIndex, line[line.index(after: close)] == "(",
                  let paren = line[close...].firstIndex(of: ")") {
                let text = String(line[line.index(after: open)..<close])
                let tail = line.index(after: paren)
                line = String(line[..<open]) + text + String(line[tail...])
            }
            lines.append(line)
        }
        // Лишние пробелы от слипшихся конструкций и пустой хвост.
        var result = lines.joined(separator: "\n")
        while result.contains("\n\n\n") { result = result.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Короткая выжимка для пузыря: строки сжаты в абзац через « · », не длиннее лимита.
    public static func excerpt(_ plain: String, limit: Int = 280) -> String {
        let lines = plain.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let joined = lines.joined(separator: " · ")
        guard joined.count > limit else { return joined }
        let cut = joined.index(joined.startIndex, offsetBy: limit)
        return String(joined[..<cut]).trimmingCharacters(in: .whitespaces) + "…"
    }
}
