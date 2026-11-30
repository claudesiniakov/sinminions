import Foundation
import XCTest
import SinMinionsCore

final class PomodoroTests: XCTestCase {
    func testPauseRestoreAndManualBreak() throws {
        var timer = Pomodoro()
        let start = Date()
        timer.goal = "Бриф"
        timer.toggle(at: start)
        timer.toggle(at: start.addingTimeInterval(100))
        timer = try JSONDecoder().decode(Pomodoro.self, from: JSONEncoder().encode(timer))
        XCTAssertEqual(timer.remaining(at: start.addingTimeInterval(500)), 1400)
        timer.toggle(at: start.addingTimeInterval(500))
        XCTAssertEqual(timer.expire(at: start.addingTimeInterval(4000)), .work)
        XCTAssertNil(timer.expire(at: start.addingTimeInterval(4001)))
        XCTAssertNil(timer.start)
        XCTAssertEqual(timer.entries.first?.seconds, 1500)
        XCTAssertEqual(timer.entries.first?.goal, "Бриф")
        XCTAssertEqual(timer.phase, .shortBreak)
        let entry = try XCTUnwrap(timer.entries.first)
        timer.toggleAchievement(entry.id)
        XCTAssertEqual(timer.entries.first?.achieved, true)
    }

    func testEarlyStopAndFourthInterval() {
        var timer = Pomodoro()
        var now = Date()
        timer.toggle(at: now)
        timer.stop(at: now.addingTimeInterval(40))
        XCTAssertEqual(timer.entries.first?.seconds, 40)
        XCTAssertEqual(timer.completedWork, 0)
        for cycle in 1...4 {
            timer.toggle(at: now)
            now = now.addingTimeInterval(1500)
            XCTAssertEqual(timer.expire(at: now), .work)
            XCTAssertEqual(timer.phase, cycle == 4 ? .longBreak : .shortBreak)
            timer.toggle(at: now)
            now = now.addingTimeInterval(Double(timer.phase.seconds))
            XCTAssertNotNil(timer.expire(at: now))
        }
        XCTAssertEqual(timer.phase, .work)
        XCTAssertEqual(timer.entries.count, 9)
    }
}

// MARK: - Простой и сон

extension PomodoroTests {
    /// Приложение закрыли с запущенным таймером и вернулись через сутки:
    /// работа не засчитывается, записи нет, цель остаётся.
    func testAbandonAfterDowntime() {
        var timer = Pomodoro()
        let started = Date().addingTimeInterval(-86400)
        timer.goal = "Бриф"
        timer.toggle(at: started)
        XCTAssertTrue(timer.entries.isEmpty)
        timer.abandon()
        XCTAssertNil(timer.start)
        XCTAssertNil(timer.deadline)
        XCTAssertEqual(timer.phase, .work)
        XCTAssertEqual(timer.completedWork, 0)
        XCTAssertEqual(timer.goal, "Бриф")
        XCTAssertTrue(timer.entries.isEmpty, "фантомная сессия не попадает в журнал")
        XCTAssertEqual(timer.remaining(at: Date()), 1500)
    }

    /// Сон Mac не идёт в интервал: дедлайн сдвигается, работа завершается позже.
    func testSleepShiftsDeadline() {
        var timer = Pomodoro()
        let start = Date()
        timer.toggle(at: start)
        timer.postpone(by: 600)
        XCTAssertNil(timer.expire(at: start.addingTimeInterval(1500)), "1500 секунд ещё не прошли")
        XCTAssertEqual(timer.expire(at: start.addingTimeInterval(2100)), .work)
        XCTAssertEqual(timer.entries.first?.seconds, 1500)
    }

    /// После сна, который съел весь остаток, интервал бросается, а не засчитывается.
    func testAbandonAfterLongSleep() {
        var timer = Pomodoro()
        let start = Date()
        timer.toggle(at: start)
        timer.postpone(by: 3600)
        XCTAssertNotNil(timer.deadline)
        timer.abandon()
        XCTAssertTrue(timer.entries.isEmpty)
        XCTAssertNil(timer.start)
        XCTAssertEqual(timer.phase, .work)
    }

    /// Сдвиг не работает для паузы: там дедлайна нет.
    func testPostponeIgnoredWhilePaused() {
        var timer = Pomodoro()
        let start = Date()
        timer.toggle(at: start)
        timer.toggle(at: start.addingTimeInterval(10))
        let wasRemaining = timer.remaining(at: start.addingTimeInterval(100))
        timer.postpone(by: 600)
        XCTAssertEqual(timer.remaining(at: start.addingTimeInterval(100)), wasRemaining)
    }
}

// MARK: - Журнал и границы

extension PomodoroTests {
    /// Досрочно завершённый перерыв возвращает к работе и помечается как незавершённый.
    func testEarlyStopDuringBreak() {
        var timer = Pomodoro()
        var now = Date()
        for _ in 1...4 {
            timer.toggle(at: now)
            now = now.addingTimeInterval(1500)
            _ = timer.expire(at: now)
            timer.toggle(at: now)
            now = now.addingTimeInterval(Double(timer.phase.seconds))
            _ = timer.expire(at: now)
        }
        timer.toggle(at: now) // работа №5
        now = now.addingTimeInterval(1500)
        _ = timer.expire(at: now)
        XCTAssertEqual(timer.phase, .shortBreak)
        timer.toggle(at: now)
        timer.stop(at: now.addingTimeInterval(30))
        XCTAssertEqual(timer.phase, .work)
        XCTAssertEqual(timer.entries.last?.phase, .shortBreak)
        XCTAssertEqual(timer.entries.last?.completed, false)
        XCTAssertEqual(timer.entries.last?.seconds, 30)
    }

    /// Отметить цель можно только у завершённого рабочего интервала с целью.
    func testAchievementGuards() {
        var timer = Pomodoro()
        let now = Date()
        timer.toggle(at: now)
        timer.stop(at: now.addingTimeInterval(60)) // без цели, досрочно
        let entry = timer.entries[0]
        timer.toggleAchievement(entry.id)
        XCTAssertEqual(timer.entries[0].achieved, false)
    }

    /// Журнал обрезается до лимита, старые записи уходят.
    func testJournalIsBounded() {
        var timer = Pomodoro()
        var now = Date()
        for index in 0..<(Pomodoro.journalLimit + 3) {
            timer.goal = "цель \(index)"
            timer.toggle(at: now)
            now = now.addingTimeInterval(1500)
            _ = timer.expire(at: now)
            timer.toggle(at: now)
            now = now.addingTimeInterval(Double(timer.phase.seconds))
            _ = timer.expire(at: now)
        }
        XCTAssertEqual(timer.entries.count, Pomodoro.journalLimit)
        // Последняя запись — перерыв (без цели); смотрим последний рабочий интервал.
        XCTAssertEqual(timer.entries.last { $0.phase == .work }?.goal, "цель \(Pomodoro.journalLimit + 2)")
    }

    /// «Очистить журнал» убирает записи и счётчик циклов.
    func testClearJournal() {
        var timer = Pomodoro()
        let now = Date()
        timer.toggle(at: now)
        timer.stop(at: now.addingTimeInterval(60))
        XCTAssertFalse(timer.entries.isEmpty)
        timer.clearJournal()
        XCTAssertTrue(timer.entries.isEmpty)
        XCTAssertEqual(timer.completedWork, 0)
        XCTAssertEqual(timer.phase, .work)
    }
}

// MARK: - Автовключение этапов

extension PomodoroTests {
    /// После завершения работы сразу начинается перерыв, после перерыва — работа.
    func testAutoStartsNextPhase() {
        var timer = Pomodoro()
        let start = Date()
        timer.toggle(at: start)
        XCTAssertEqual(timer.expire(at: start.addingTimeInterval(1500)), .work)
        XCTAssertNil(timer.start)
        timer.startNext(at: start.addingTimeInterval(1500))
        XCTAssertEqual(timer.phase, .shortBreak)
        XCTAssertNotNil(timer.deadline)
        XCTAssertEqual(timer.remaining(at: start.addingTimeInterval(1500)), 300)

        XCTAssertEqual(timer.expire(at: start.addingTimeInterval(1800)), .shortBreak)
        timer.startNext(at: start.addingTimeInterval(1800))
        XCTAssertEqual(timer.phase, .work)
        XCTAssertNotNil(timer.deadline)
        XCTAssertEqual(timer.remaining(at: start.addingTimeInterval(1800)), 1500)
    }

    /// startNext ничего не делает, если этап уже идёт: таймер не перезапускается.
    func testAutoStartIgnoredWhileRunning() {
        var timer = Pomodoro()
        let start = Date()
        timer.toggle(at: start)
        let deadline = timer.deadline
        timer.startNext(at: start.addingTimeInterval(10))
        XCTAssertEqual(timer.deadline, deadline)
        XCTAssertEqual(timer.remaining(at: start.addingTimeInterval(100)), 1400)
    }
}
