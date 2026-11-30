import Foundation

public struct Pomodoro: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        case work, shortBreak, longBreak
        public var seconds: Int {
            switch self { case .work: return 1500; case .shortBreak: return 300; case .longBreak: return 900 }
        }
    }
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let phase: Phase
        public let start: Date
        public let seconds: Int
        public let goal: String
        public let completed: Bool
        public var achieved = false
    }

    /// Сколько интервалов хранит журнал.
    public static let journalLimit = 500

    public private(set) var phase = Phase.work
    public private(set) var deadline: Date?
    public private(set) var start: Date?
    private var pausedRemaining: TimeInterval = 0
    public private(set) var completedWork = 0
    public private(set) var entries: [Entry] = []
    public var goal = ""
    public init() {}

    public func remaining(at now: Date) -> TimeInterval {
        if let deadline { return max(0, min(Double(phase.seconds), deadline.timeIntervalSince(now))) }
        return start == nil ? Double(phase.seconds) : pausedRemaining
    }

    public mutating func toggle(at now: Date) {
        if expire(at: now) != nil { return }
        if deadline != nil {
            pausedRemaining = remaining(at: now)
            deadline = nil
        } else {
            deadline = now.addingTimeInterval(remaining(at: now))
            if start == nil { start = now }
        }
    }

    @discardableResult public mutating func expire(at now: Date) -> Phase? {
        guard let deadline, now >= deadline else { return nil }
        let finished = phase
        finish(at: deadline, completed: true)
        return finished
    }

    public mutating func stop(at now: Date) {
        if expire(at: now) == nil { finish(at: now, completed: false) }
    }

    /// Бросить интервал, который прошёл без приложения: оно было закрыто или спало,
    /// поэтому работа не засчитывается и перерыв не начисляется. Запись в журнал
    /// не создаётся — лучше пустая история, чем чужие 25 минут. Цель остаётся в поле.
    public mutating func abandon() {
        start = nil
        deadline = nil
        pausedRemaining = 0
        phase = .work
    }

    /// Начать следующий этап сразу после завершения предыдущего:
    /// работа → перерыв, перерыв → работа. Вызывается, когда пользователь включил автовключение.
    public mutating func startNext(at now: Date) {
        guard start == nil, deadline == nil else { return }
        toggle(at: now)
    }

    /// Сдвинуть дедлайн вперёд: время сна Mac не должно идти в интервал.
    public mutating func postpone(by seconds: TimeInterval) {
        guard let deadline, seconds > 0 else { return }
        self.deadline = deadline.addingTimeInterval(seconds)
    }

    private mutating func finish(at now: Date, completed: Bool) {
        guard let start else { return }
        let elapsed = phase.seconds - Int(ceil(remaining(at: now)))
        entries.append(Entry(id: UUID(), phase: phase, start: start, seconds: elapsed,
                             goal: phase == .work ? goal : "", completed: completed))
        // Журнал не растёт без предела: старые интервалы не нужны, а JSON живёт в настройках.
        if entries.count > Self.journalLimit { entries.removeFirst(entries.count - Self.journalLimit) }
        if phase == .work {
            goal = ""
            if completed {
                completedWork += 1
                phase = completedWork.isMultiple(of: 4) ? .longBreak : .shortBreak
            }
        } else { phase = .work }
        self.start = nil
        deadline = nil
        pausedRemaining = 0
    }

    /// Начать историю заново: и записи, и счётчик циклов.
    public mutating func clearJournal() {
        entries.removeAll()
        completedWork = 0
    }

    public mutating func toggleAchievement(_ id: UUID) {
        if let i = entries.firstIndex(where: { $0.id == id && $0.phase == .work && $0.completed && !$0.goal.isEmpty }) {
            entries[i].achieved.toggle()
        }
    }
}
