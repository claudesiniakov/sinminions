import Foundation

/// История отправленных реплик для стрелок ↑/↓ в строке ввода.
///
/// Хранит последние `limit` строк. Указатель живёт между вызовами: пока пользователь
/// листает историю, `older`/`newer` возвращают предыдущую и следующую реплику. Текст,
/// который был в поле до первого ↑, сохраняется и возвращается, когда листание вниз
/// проходит самую новую реплику.
public struct InputHistory: Equatable, Sendable {
    public static let limit = 50

    public private(set) var entries: [String] = []
    /// Позиция в истории; nil — пользователь ещё не листал (поле содержит свой текст).
    public private(set) var index: Int?
    /// Недописанный текст из поля на момент первого ↑.
    public private(set) var draft = ""

    public init() {}

    /// Добавляет отправленную строку и сбрасывает листание.
    public mutating func remember(_ text: String) {
        defer { reset() }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        // Повтор той же строки не дублируем: ↑ после одинаковых вопросов бесполезен.
        if entries.last == line { return }
        entries.append(line)
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
    }

    /// Предыдущая (более старая) реплика; nil — листать нечего.
    /// `draft` — текст в поле сейчас: запоминается при входе в историю.
    public mutating func older(draft current: String = "") -> String? {
        guard !entries.isEmpty else { return nil }
        if index == nil { draft = current }
        let next = (index ?? entries.count) - 1
        index = max(next, 0)
        return entries[index ?? 0]
    }

    /// Следующая (более новая) реплика. За самой новой — сохранённый черновик.
    /// nil — пользователь не листал историю, поле трогать не нужно.
    public mutating func newer() -> String? {
        guard let current = index else { return nil }
        if current + 1 >= entries.count {
            let restored = draft
            reset()
            return restored
        }
        index = current + 1
        return entries[current + 1]
    }

    /// Выход из листания без возврата черновика.
    public mutating func reset() {
        index = nil
        draft = ""
    }
}
