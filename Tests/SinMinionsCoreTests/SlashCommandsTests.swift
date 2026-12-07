import XCTest
@testable import SinMinionsCore

final class SlashCommandsTests: XCTestCase {
    func testParseLatinAndRussianVariants() {
        XCTAssertEqual(SlashParser.parse("/pomo"), .command(.pomo))
        XCTAssertEqual(SlashParser.parse("/помодоро"), .command(.pomo))
        XCTAssertEqual(SlashParser.parse("/Помодоро"), .command(.pomo))
        XCTAssertEqual(SlashParser.parse("/help"), .command(.help))
        XCTAssertEqual(SlashParser.parse("/?"), .command(.help))
        XCTAssertEqual(SlashParser.parse("/справка"), .command(.help))
        XCTAssertEqual(SlashParser.parse("/zsh"), .command(.shell))
    }

    func testParseIgnoresCaseAndArgs() {
        XCTAssertEqual(SlashParser.parse("/COFFEE"), .command(.coffee))
        // Аргументов у команд нет: берётся первое слово.
        XCTAssertEqual(SlashParser.parse("/кофе сейчас и навсегда"), .command(.coffee))
    }

    func testParseNotACommandAndUnknown() {
        XCTAssertEqual(SlashParser.parse("привет, как дела?"), .notACommand)
        XCTAssertEqual(SlashParser.parse(" /clear "), .command(.clear))
        XCTAssertEqual(SlashParser.parse("/такойкомандынет"), .unknown("/такойкомандынет"))
    }

    func testHintsMatchPrefixInSameLayout() {
        let hints = SlashParser.hints(for: "/ко")
        XCTAssertTrue(hints.contains { $0.name == "/кофе" })
        XCTAssertTrue(SlashParser.hints(for: "кофе").isEmpty)
        XCTAssertTrue(SlashParser.hints(for: "/кофе сейчас").isEmpty)
    }

    func testCompletionSingleAndMultiple() {
        // Единственная подсказка дополняется целиком.
        XCTAssertEqual(SlashParser.completion(for: "/пом"), "/помо")
        XCTAssertEqual(SlashParser.completion(for: "/помодоро"), nil)
        // Несколько совпадений (/помодоро и /помощь) — общее начало.
        XCTAssertEqual(SlashParser.completion(for: "/по"), "/помо")
    }

    func testHelpCoversEveryCommandIncludingPomodoro() {
        let help = SlashParser.helpLines.joined(separator: "\n")
        for command in SlashCommand.allCases {
            guard let variants = SlashParser.names[command] else { continue }
            let latin = variants.first { $0.hasPrefix("/") && $0.range(of: "[а-яё]", options: .regularExpression) == nil }
            XCTAssertTrue(latin.map { help.contains($0) } ?? false, "в справке нет \(String(describing: latin))")
        }
        // Русские названия перечислены все, включая /помодоро (его раньше теряли).
        XCTAssertTrue(help.contains("/помодоро"))
        XCTAssertTrue(help.contains("/помощь"))
    }
}
