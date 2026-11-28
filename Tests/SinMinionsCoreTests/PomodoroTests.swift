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
