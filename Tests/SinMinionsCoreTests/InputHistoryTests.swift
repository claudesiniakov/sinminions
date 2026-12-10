import XCTest
@testable import SinMinionsCore

/// История ввода для стрелок ↑/↓ в чате.
final class InputHistoryTests: XCTestCase {
    func testOlderWalksBackFromNewest() {
        var history = InputHistory()
        history.remember("первый")
        history.remember("второй")
        XCTAssertEqual(history.older(), "второй")
        XCTAssertEqual(history.older(), "первый")
        // Дальше история не двигается: первая реплика остаётся на экране.
        XCTAssertEqual(history.older(), "первый")
    }

    func testNewerWalksForwardAndEndsWithDraft() {
        var history = InputHistory()
        history.remember("первый")
        history.remember("второй")
        _ = history.older()
        _ = history.older()
        XCTAssertEqual(history.newer(), "второй")
        XCTAssertEqual(history.newer(), "", "после последней реплики — черновик (пустой)")
        XCTAssertNil(history.newer(), "дальше листать нечего")
    }

    func testDraftSurvivesBrowsing() {
        var history = InputHistory()
        history.remember("старое")
        XCTAssertEqual(history.older(draft: "недописан"), "старое")
        // Повторный ↑ на первой реплике не затирает черновик текстом из поля.
        XCTAssertEqual(history.older(draft: "старое"), "старое")
        XCTAssertEqual(history.newer(), "недописан")
        XCTAssertNil(history.index)
    }

    func testDownWithoutBrowsingKeepsInput() {
        var history = InputHistory()
        history.remember("было")
        XCTAssertNil(history.newer(), "↓ без листания не должен трогать поле ввода")
    }

    func testRememberDropsDraft() {
        var history = InputHistory()
        history.remember("раз")
        _ = history.older(draft: "черновик")
        history.remember("два")
        XCTAssertEqual(history.draft, "")
        XCTAssertNil(history.index)
    }

    func testRememberResetsBrowsing() {
        var history = InputHistory()
        history.remember("один")
        _ = history.older()
        history.remember("два")
        XCTAssertEqual(history.older(), "два")
    }

    func testEmptyAndDuplicateLinesAreIgnored() {
        var history = InputHistory()
        history.remember("   ")
        XCTAssertTrue(history.entries.isEmpty)
        history.remember("одно и то же")
        history.remember("одно и то же")
        XCTAssertEqual(history.entries, ["одно и то же"])
    }

    func testHistoryIsBounded() {
        var history = InputHistory()
        for index in 0..<(InputHistory.limit + 20) { history.remember("строка \(index)") }
        XCTAssertEqual(history.entries.count, InputHistory.limit)
        XCTAssertEqual(history.entries.last, "строка \(InputHistory.limit + 19)")
        XCTAssertEqual(history.entries.first, "строка 20")
    }

    func testEmptyHistoryReturnsNil() {
        var history = InputHistory()
        XCTAssertNil(history.older())
        XCTAssertNil(history.newer())
    }
}
