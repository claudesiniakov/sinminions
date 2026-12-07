import XCTest
@testable import SinMinionsCore

final class ChatStreamTests: XCTestCase {
    // MARK: - OpenAI (GigaChat, DeepSeek, GPT, Grok, Gemini)

    func testOpenAIDeltasInOrder() {
        let parser = ChatStreamParser(.openAI)
        parser.feed(line: #"data: {"choices":[{"delta":{"content":"Прив"}}]}"#)
        XCTAssertEqual(parser.feed(line: ""), ["Прив"])
        parser.feed(line: #"data: {"choices":[{"delta":{"content":"ет, боец"}}]}"#)
        XCTAssertEqual(parser.feed(line: ""), ["ет, боец"])
        XCTAssertEqual(parser.content, "Привет, боец")
        XCTAssertFalse(parser.finished)
    }

    func testOpenAIDoneAndFinishReason() {
        let parser = ChatStreamParser(.openAI)
        parser.feed(line: #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#)
        parser.feed(line: "")
        parser.feed(line: "data: [DONE]")
        parser.feed(line: "")
        XCTAssertTrue(parser.feed(line: "").isEmpty)
        XCTAssertTrue(parser.finished)
        XCTAssertEqual(parser.finishReason, "stop")
    }

    func testOpenAIUsageFromLastChunkWins() {
        let parser = ChatStreamParser(.openAI)
        parser.feed(line: #"data: {"choices":[{"delta":{"content":"а"}}],"usage":{"prompt_tokens":10,"completion_tokens":2}}"#)
        parser.feed(line: "")
        parser.feed(line: #"data: {"choices":[{"delta":{"content":"б"}}],"usage":{"prompt_tokens":10,"completion_tokens":7}}"#)
        parser.feed(line: "")
        XCTAssertEqual(parser.usage, TokenUsage(input: 10, output: 7))
        XCTAssertEqual(parser.content, "аб")
    }

    func testOpenAIToleratesDataWithoutSpaceAndComments() {
        let parser = ChatStreamParser(.openAI)
        parser.feed(line: #"data:{"choices":[{"delta":{"content":"ок"}}]}"#)
        XCTAssertEqual(parser.feed(line: ""), ["ок"])
        XCTAssertTrue(parser.feed(line: ": keep-alive").isEmpty)
        parser.feed(line: "")
        XCTAssertTrue(parser.feed(line: "").isEmpty)
        XCTAssertEqual(parser.content, "ок")
    }

    func testOpenAIBrokenJSONIgnored() {
        let parser = ChatStreamParser(.openAI)
        parser.feed(line: "data: {не-json")
        parser.feed(line: "")
        XCTAssertEqual(parser.content, "")
        XCTAssertFalse(parser.finished)
    }

    // MARK: - Anthropic

    func testAnthropicDeltasAndUsage() {
        let parser = ChatStreamParser(.anthropic)
        parser.feed(line: "event: message_start")
        parser.feed(line: #"data: {"type":"message_start","message":{"usage":{"input_tokens":25,"output_tokens":1}}}"#)
        parser.feed(line: "")
        parser.feed(line: "event: content_block_delta")
        parser.feed(line: #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Стой смирно"}}"#)
        XCTAssertEqual(parser.feed(line: ""), ["Стой смирно"])
        parser.feed(line: "event: content_block_delta")
        parser.feed(line: #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"."}}"#)
        XCTAssertEqual(parser.feed(line: ""), ["."])
        parser.feed(line: "event: message_delta")
        parser.feed(line: #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":9}}"#)
        parser.feed(line: "")
        parser.feed(line: "event: message_stop")
        parser.feed(line: #"data: {"type":"message_stop"}"#)
        parser.feed(line: "")
        XCTAssertTrue(parser.finished)
        XCTAssertEqual(parser.finishReason, "end_turn")
        XCTAssertEqual(parser.content, "Стой смирно.")
        // Входной расход сохранён, выходной — из message_delta.
        XCTAssertEqual(parser.usage, TokenUsage(input: 25, output: 9))
    }

    func testAnthropicThinkingBlocksSkipped() {
        let parser = ChatStreamParser(.anthropic)
        parser.feed(line: #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"думаю"}}"#)
        parser.feed(line: "")
        XCTAssertEqual(parser.content, "")
    }

    func testAnthropicErrorEvent() {
        let parser = ChatStreamParser(.anthropic)
        parser.feed(line: "event: error")
        parser.feed(line: #"data: {"type":"error","error":{"type":"overloaded_error","message":"Перегружено"}}"#)
        parser.feed(line: "")
        XCTAssertEqual(parser.errorMessage, "Перегружено")
        XCTAssertFalse(parser.finished)
    }

    // MARK: - Общее

    func testCarriageReturnStripped() {
        let parser = ChatStreamParser(.openAI)
        parser.feed(line: #"data: {"choices":[{"delta":{"content":"ок"}}]}"# + "\r")
        XCTAssertEqual(parser.feed(line: ""), ["ок"])
    }

    func testFinishFlushesTrailingEvent() {
        let parser = ChatStreamParser(.openAI)
        parser.feed(line: #"data: {"choices":[{"delta":{"content":"хвост"}}]}"#)
        XCTAssertEqual(parser.finish(), ["хвост"])
        XCTAssertEqual(parser.content, "хвост")
        // Повторный finish — ничего.
        XCTAssertTrue(parser.finish().isEmpty)
    }
}
