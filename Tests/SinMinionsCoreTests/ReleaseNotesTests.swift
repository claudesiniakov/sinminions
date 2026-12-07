import XCTest
@testable import SinMinionsCore

final class ReleaseNotesTests: XCTestCase {
    func testPlainStripsMarkdown() {
        let markdown = """
        ## 0.1.57

        - **Клик мимо окон** закрывает чат и журнал: это явное «убери».
        - Журнал перетаскивается за `заголовок`, как в [терминале](https://example.com).

        ### Помидор
        * Таймер стал компактнее
        """
        let plain = ReleaseNotes.plain(from: markdown)
        XCTAssertEqual(plain, """
        0.1.57

        • Клик мимо окон закрывает чат и журнал: это явное «убери».
        • Журнал перетаскивается за заголовок, как в терминале.

        Помидор
        • Таймер стал компактнее
        """)
    }

    func testPlainCollapsesExtraBlanksAndTrims() {
        let plain = ReleaseNotes.plain(from: "\n\nЗаметка\n\n\n\nЕщё\n\n")
        XCTAssertEqual(plain, "Заметка\n\nЕщё")
    }

    func testPlainKeepsDashInsideSentence() {
        // «-» не в начале строки — маркером списка не считается.
        let plain = ReleaseNotes.plain(from: "Один — два")
        XCTAssertEqual(plain, "Один — два")
    }

    func testExcerptJoinsLinesAndCuts() {
        let notes = "Первый пункт\nВторой пункт"
        XCTAssertEqual(ReleaseNotes.excerpt(notes), "Первый пункт · Второй пункт")
        let long = String(repeating: "слово ", count: 100).trimmingCharacters(in: .whitespaces)
        let excerpt = ReleaseNotes.excerpt(long, limit: 50)
        XCTAssertLessThanOrEqual(excerpt.count, 51)
        XCTAssertTrue(excerpt.hasSuffix("…"))
    }

    func testExcerptOfEmptyNotes() {
        XCTAssertEqual(ReleaseNotes.excerpt(ReleaseNotes.plain(from: "")), "")
    }
}
