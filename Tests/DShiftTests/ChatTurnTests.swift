import Foundation
import Testing

@testable import DShift

/// One turn of the agent loop, from the question to the last reply.
@MainActor
struct ChatTurnTests {
    @Test func answersAndCarriesTheConversationForward() async throws {
        let chat = try ChatHarness([.reply(Reply.text("Hi.")), .reply(Reply.text("Still here."))])
        try await chat.ask("hello")
        try await chat.ask("again")

        #expect(chat.texts == ["hello", "Hi.", "again", "Still here."])
        #expect(chat.requests.map(\.count) == [1, 3])
        #expect(chat.model.title == "hello")
        #expect(chat.history == ["user: hello", "assistant: Hi.", "user: again", "assistant: Still here."])
    }

    @Test func blankInputSendsNothing() throws {
        let chat = try ChatHarness()
        chat.send(" \n ")
        #expect(!chat.model.isRunning)
        #expect(chat.model.entries.isEmpty)
    }

    @Test func runsToolsInOrderAndReturnsTheirResults() async throws {
        var ran: [String] = []
        let tool = FakeTool(body: { input, _, _ in
            ran.append(input["n"] as? String ?? "")
            return ToolOutput(text: "result \(ran.count)")
        })
        let chat = try ChatHarness(
            [
                .reply(
                    Reply.tool("act", id: "a", input: #"{"n":"one"}"#)
                        + Reply.tool("act", id: "b", input: #"{"n":"two"}"#, index: 1) + Reply.toolUse),
                .reply(Reply.text("Both done.")),
            ], tools: [tool])
        try await chat.ask("go")

        #expect(ran == ["one", "two"])
        #expect(chat.results.map { $0["tool_use_id"] as? String } == ["a", "b"])
        #expect(chat.results.map(ChatHarness.text) == ["result 1", "result 2"])
        #expect(chat.calls.map(\.status) == [.succeeded, .succeeded])
    }

    /// The API rejects a thinking block whose text or signature changed.
    @Test func returnsThinkingBlocksUnchanged() async throws {
        let thinking: [StreamEvent] = [
            .blockStart(index: 0, block: ["type": "thinking", "thinking": "", "signature": ""]),
            .blockDelta(index: 0, delta: ["type": "thinking_delta", "thinking": "step "]),
            .blockDelta(index: 0, delta: ["type": "thinking_delta", "thinking": "one"]),
            .blockDelta(index: 0, delta: ["type": "signature_delta", "signature": "sig=="]),
            .blockStop(index: 0),
        ]
        let chat = try ChatHarness(
            [.reply(thinking + Reply.tool("act", index: 1) + Reply.toolUse), .reply(Reply.text("ok"))],
            tools: [FakeTool()])
        try await chat.ask("go")
        let block = (chat.requests[1][1]["content"] as? [JSON])?.first
        #expect(block?["thinking"] as? String == "step one")
        #expect(block?["signature"] as? String == "sig==")
    }

    @Test(arguments: [
        ("missing", "{}", "Unknown tool"),
        ("act", #"{"q": "#, "not valid JSON"),
        ("act", "{}", "missing \"q\""),
        ("act", #"{"q":""}"#, "non-empty"),
        ("act", #"{"q":7}"#, "non-empty"),
        ("act", #"{"q":null}"#, "non-empty"),
        ("act", #"["q"]"#, "not valid JSON"),
    ])
    func badToolCallsAreReportedToTheModelWithoutRunning(name: String, input: String, reason: String) async throws {
        var runs = 0
        let tool = FakeTool(
            required: ["q"],
            body: { _, _, _ in
                runs += 1
                return ToolOutput(text: "")
            })
        let chat = try ChatHarness(
            [.reply(Reply.tool(name, input: input) + Reply.toolUse), .reply(Reply.text("Sorry."))], tools: [tool])
        try await chat.ask("go")

        #expect(runs == 0)
        #expect(chat.results.first?["is_error"] as? Bool == true)
        #expect(ChatHarness.text(of: chat.results.first).contains(reason))
        #expect(chat.calls.first?.status == .failed)
        #expect(chat.texts.last == "Sorry.")
    }

    @Test func aFailingToolDoesNotEndTheTurn() async throws {
        let tool = FakeTool(body: { _, _, _ in throw ToolError.failed("disk full") })
        let chat = try ChatHarness(
            [.reply(Reply.tool("act") + Reply.toolUse), .reply(Reply.text("It failed."))], tools: [tool])
        try await chat.ask("go")
        #expect(ChatHarness.text(of: chat.results.first) == "disk full")
        #expect(chat.texts.last == "It failed.")
    }

    @Test func toolLimitAppliesPerQuestion() async throws {
        let call = ChatHarness.Step.reply(Reply.tool("act") + Reply.toolUse)
        let chat = try ChatHarness(
            [call, call, .reply(Reply.text("x")), call, .reply(Reply.text("y"))], tools: [FakeTool(maxCallsPerTurn: 1)])
        try await chat.ask("first")
        #expect(chat.calls.map(\.status) == [.succeeded, .failed])
        try await chat.ask("second")
        #expect(chat.calls.last?.status == .succeeded)
    }

    @Test func stopsAModelThatNeverFinishes() async throws {
        let chat = try ChatHarness(
            Array(repeating: .reply(Reply.tool("act") + Reply.toolUse), count: 50), tools: [FakeTool()])
        try await chat.ask("loop")
        #expect(chat.requests.count == 12)
        #expect(chat.texts.last == "_Stopped after 12 steps._")
        chat.steps = [.reply(Reply.text("ok"))]
        try await chat.ask("next")
        #expect(chat.texts.last == "ok")
    }

    @Test func hiddenToolsRunWithoutARow() async throws {
        let chat = try ChatHarness(
            [.reply(Reply.tool("act") + Reply.toolUse), .reply(Reply.text("ok"))], tools: [FakeTool(isHidden: true)])
        try await chat.ask("go")
        #expect(chat.calls.isEmpty)
        #expect(ChatHarness.text(of: chat.results.first) == "done")
    }

    @Test func toolScreenshotsReachTheModel() async throws {
        let jpeg = ChatArchiveTestFixture.makeAttachment(width: 4, height: 4).jpeg
        let chat = try ChatHarness(
            [.reply(Reply.tool("act") + Reply.toolUse), .reply(Reply.text("ok"))],
            tools: [FakeTool(body: { _, _, _ in ToolOutput(text: "shot", jpeg: jpeg) })])
        try await chat.ask("go")
        let image = (chat.results.first?["content"] as? [JSON])?.last
        #expect((image?["source"] as? JSON)?["data"] as? String == jpeg.base64EncodedString())
        #expect(chat.calls.first?.image != nil)
    }

    /// A key added while a chat is open has to work on the next question.
    @Test func toolsAreRebuiltForEveryQuestion() async throws {
        let call = ChatHarness.Step.reply(Reply.tool("act") + Reply.toolUse)
        let chat = try ChatHarness([call, .reply(Reply.text("x")), call, .reply(Reply.text("y"))])
        try await chat.ask("first")
        chat.toolset = [FakeTool()]
        try await chat.ask("second")
        #expect(chat.calls.map(\.status) == [.failed, .succeeded])
    }

    // MARK: - Replies that end early

    @Test func aFailedTurnIsRolledBackSoTheNextOneWorks() async throws {
        let chat = try ChatHarness(
            [
                .reply(Reply.tool("act") + Reply.toolUse),
                .failure(Reply.text("part"), ClaudeError.http(status: 529, body: "overloaded")),
                .reply(Reply.text("ok")),
            ], tools: [FakeTool()])
        try await chat.ask("first")
        #expect(chat.texts.last?.contains("HTTP 529: overloaded") == true)
        try await chat.ask("second")
        #expect(chat.requests[2].count == 1)
        // The failed turn carried the memory block, so it has to be sent again.
        #expect(Self.question(in: chat.requests[2]).contains("<memory>"))
    }

    @Test func memoryIsSentOnceUntilItChanges() async throws {
        let chat = try ChatHarness(Array(repeating: .reply(Reply.text("ok")), count: 3))
        try await chat.ask("one")
        try await chat.ask("two")
        chat.memory = "new profile"
        try await chat.ask("three")
        #expect(chat.requests.map { Self.question(in: $0).contains("<memory>") } == [true, false, true])
    }

    @Test(arguments: ["max_tokens", "refusal"])
    func aToolCallCutOffMidStreamDoesNotSpinForever(_ reason: String) async throws {
        let chat = try ChatHarness(
            [.reply(Reply.toolStart("act") + [.stopReason(reason)]), .reply(Reply.text("ok"))], tools: [FakeTool()])
        try await chat.ask("go")
        #expect(chat.calls.map(\.status) == [.cancelled])
        try await chat.ask("again")
        #expect(chat.texts.last == "ok")
    }

    @Test func aToolCallCutOffByAnErrorDoesNotSpinForever() async throws {
        let chat = try ChatHarness(
            [.failure(Reply.toolStart("act"), ClaudeError.stream("connection lost"))], tools: [FakeTool()])
        try await chat.ask("go")
        #expect(chat.calls.map(\.status) == [.cancelled])
    }

    @Test(arguments: [[], Reply.text("")])
    func anEmptyReplyDoesNotWedgeTheChat(_ events: [StreamEvent]) async throws {
        let chat = try ChatHarness([.reply(events), .reply(Reply.text("ok"))])
        try await chat.ask("first")
        #expect(chat.texts.last?.contains("Empty response") == true)
        try await chat.ask("second")
        #expect(chat.texts.last == "ok")
    }

    // MARK: - Web search

    private static func webSearch(id: String = "s1") -> [StreamEvent] {
        [
            .blockStart(index: 0, block: ["type": "server_tool_use", "id": id, "name": "web_search", "input": JSON()]),
            .blockDelta(index: 0, delta: ["type": "input_json_delta", "partial_json": #"{"query":"swift"}"#]),
            .blockStop(index: 0),
        ]
    }

    private static func webResult(_ content: Any, index: Int) -> [StreamEvent] {
        [
            .blockStart(
                index: index, block: ["type": "web_search_tool_result", "tool_use_id": "s1", "content": content]),
            .blockStop(index: index),
        ]
    }

    private static let hit: [JSON] = [["title": "Swift", "url": "https://swift.org"]]

    @Test func webSearchShowsItsResults() async throws {
        let chat = try ChatHarness([.reply(Self.webSearch() + Self.webResult(Self.hit, index: 1))])
        try await chat.ask("go")
        #expect(chat.calls.first?.status == .succeeded)
        #expect(chat.calls.first?.output == "Swift\n  https://swift.org")
    }

    @Test func webSearchShowsItsError() async throws {
        let error: JSON = ["type": "web_search_tool_result_error", "error_code": "max_uses_exceeded"]
        let chat = try ChatHarness([.reply(Self.webSearch() + Self.webResult(error, index: 1))])
        try await chat.ask("go")
        #expect(chat.calls.first?.status == .failed)
        #expect(chat.calls.first?.output == "Error: max_uses_exceeded")
    }

    /// A long search pauses the turn, and its result arrives in the next response.
    @Test func webSearchFinishesAcrossAPausedTurn() async throws {
        let chat = try ChatHarness([
            .reply(Self.webSearch() + [.stopReason("pause_turn")]),
            .reply(Self.webResult(Self.hit, index: 0) + Reply.text("Found it.", index: 1)),
        ])
        try await chat.ask("go")
        #expect(chat.calls.first?.status == .succeeded)
        #expect(chat.texts.last == "Found it.")
    }

    private static func question(in messages: [JSON]) -> String {
        (messages.last?["content"] as? [JSON])?.last?["text"] as? String ?? ""
    }
}
