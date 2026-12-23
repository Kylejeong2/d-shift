import Foundation
import Testing

@testable import DShift

struct PilotProtocolTests {
    private let model = PilotModel(
        id: "test", title: "Test", model: "test-model", serviceTier: "ultrafast", effort: "low",
        inputPrice: 0, cachedPrice: 0, outputPrice: 0)

    private func parse(_ messages: String...) throws -> [PilotStreamEvent] {
        var calls: [String: String] = [:]
        return try messages.flatMap {
            try PilotProtocol.events(from: PilotProtocol.decode(Data($0.utf8)), calls: &calls)
        }
    }

    @Test func requestCarriesModelSettings() {
        let body = PilotProtocol.request(
            model: model, instructions: "Act", tools: [["name": "act"]], input: [], previousResponseID: "r1")
        #expect(body["model"] as? String == "test-model")
        #expect(body["instructions"] as? String == "Act")
        #expect((body["tools"] as? [JSON])?.count == 1)
        #expect(body["store"] as? Bool == false)
        #expect(body["parallel_tool_calls"] as? Bool == false)
        #expect(body["service_tier"] as? String == "ultrafast")
        #expect((body["reasoning"] as? JSON)?["effort"] as? String == "low")
        #expect(body["previous_response_id"] as? String == "r1")
    }

    @Test func requestOmitsUnsetFields() {
        let plain = PilotModel(
            id: "plain", title: "Plain", model: "plain", serviceTier: nil, effort: nil,
            inputPrice: 0, cachedPrice: 0, outputPrice: 0)
        let body = PilotProtocol.request(model: plain, instructions: "", tools: [], input: [])
        for key in ["service_tier", "reasoning", "previous_response_id"] { #expect(body[key] == nil) }
    }

    @Test func inputsCarryTextAndImages() throws {
        let jpeg = Data([1, 2, 3])
        let user = try #require(PilotProtocol.items(for: .user(text: "hi", jpeg: jpeg)).first)
        let content = try #require(user["content"] as? [JSON])
        #expect(user["role"] as? String == "user")
        #expect(content.map { $0["type"] as? String } == ["input_text", "input_image"])
        #expect(content[1]["image_url"] as? String == "data:image/jpeg;base64,AQID")
        #expect(content[1]["detail"] as? String == "original")

        let results = PilotProtocol.items(
            results: [PilotToolResult(callID: "c1", text: "done")], userText: "also this")
        #expect(results.map { $0["type"] as? String } == ["function_call_output", "message"])
        #expect((results.last?["content"] as? [JSON])?.first?["text"] as? String == "also this")
        #expect(results.first?["type"] as? String == "function_call_output")
        #expect(results.first?["call_id"] as? String == "c1")
        #expect((results.first?["output"] as? [JSON])?.first?["text"] as? String == "done")
    }

    @Test func parsesAFunctionCallResponse() throws {
        let events = try parse(
            #"{"type":"response.created","response":{"id":"r1"}}"#,
            #"{"type":"response.output_text.delta","delta":"On it"}"#,
            #"""
            {"type":"response.output_item.added",
            "item":{"type":"function_call","id":"i1","call_id":"c1","name":"act"}}
            """#,
            #"{"type":"response.function_call_arguments.delta","item_id":"i1","delta":"{}"}"#,
            #"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"c1","arguments":"{}"}}"#,
            #"""
            {"type":"response.completed","response":{"id":"r1","usage":
            {"input_tokens":9,"input_tokens_details":{"cached_tokens":4},"output_tokens":2}}}
            """#)
        #expect(
            events == [
                .responseStarted(id: "r1"), .text("On it"), .callStarted(callID: "c1", name: "act"),
                .callArguments(callID: "c1", delta: "{}"), .callFinished(callID: "c1", arguments: "{}"),
                .responseFinished(id: "r1", steered: false, inputTokens: 9, cachedTokens: 4, outputTokens: 2),
            ])
    }

    @Test func onlySteeringMayEndAResponseEarly() throws {
        let steered = try parse(
            #"{"type":"response.incomplete","response":{"id":"r1","incomplete_details":{"reason":"steered"}}}"#)
        #expect(
            steered == [
                .responseFinished(id: "r1", steered: true, inputTokens: 0, cachedTokens: 0, outputTokens: 0)
            ])
        #expect(throws: PilotError.self) {
            try parse(
                #"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#)
        }
    }

    @Test func errorsKeepTheServerMessage() throws {
        for message in [
            #"{"type":"error","message":"busy"}"#,
            #"{"type":"error","error":{"code":"x","message":"busy"}}"#,
            #"{"type":"response.failed","response":{"error":{"message":"busy"}}}"#,
        ] {
            #expect(throws: PilotError.transport("busy")) { try parse(message) }
        }
        #expect(
            try parse(#"{"type":"response.steer.failed","error":{"message":"late"}}"#) == [.steerFailed("late")])
        #expect(try parse(#"{"type":"response.in_progress"}"#) == [.activity])
        #expect(throws: PilotError.self) { try parse("not json") }
    }

    @Test func readsServerSentEventLines() throws {
        #expect(try PilotProtocol.decode(line: "event: ping") == nil)
        #expect(try PilotProtocol.decode(line: "data: [DONE]") == nil)
        #expect(try PilotProtocol.decode(line: #"data:{"type":"error"}"#)?["type"] as? String == "error")
    }

    @Test func historyKeepsReplayableFieldsAndTheNewestImages() throws {
        let done = try PilotProtocol.decode(
            Data(
                #"""
                {"type":"response.output_item.done","item":{"type":"function_call","id":"i1","status":"completed",
                "call_id":"c1","name":"act","arguments":"{}"}}
                """#.utf8))
        let call = try #require(PilotProtocol.historyItem(from: done))
        #expect(Set(call.keys) == ["type", "call_id", "name", "arguments"])

        let jpeg = Data([1])
        let history =
            PilotProtocol.items(for: .user(text: "a", jpeg: jpeg))
            + PilotProtocol.items(results: [PilotToolResult(callID: "c1", text: "b", jpeg: jpeg)], userText: nil)
            + PilotProtocol.items(for: .user(text: "c", jpeg: jpeg))
        let trimmed = PilotProtocol.keepingNewestImages(2, in: history)
        let types = trimmed.map { (($0["content"] ?? $0["output"]) as? [JSON])?.last?["type"] as? String }
        #expect(types == ["input_text", "input_image", "input_image"])
    }

    @Test func fallbackEndsAtTerra() throws {
        let fastest = try #require(PilotModels.all.first)
        let second = try #require(PilotModels.fallback(for: fastest))
        let third = try #require(PilotModels.fallback(for: second))
        #expect([fastest.id, second.id, third.id] == ["fastest", "sol61", "terra"])
        #expect(PilotModels.fallback(for: third) == nil)
    }

    @Test func customServersNeedAnEncryptedOrLocalAddress() throws {
        #expect(try PilotModels.validatedBase("https://example.com/v1").host() == "example.com")
        #expect(try PilotModels.validatedBase("http://localhost:8000/v1").port == 8000)
        for text in ["http://example.com", "ftp://localhost", "", "example.com"] {
            #expect(throws: PilotError.self) { try PilotModels.validatedBase(text) }
        }
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PilotHTTPTransportTests {
    private let server = ScriptedModelServer()

    private func makeTransport() throws -> PilotHTTPTransport {
        let model = PilotModel(
            id: "test", title: "Test", model: "test-model", serviceTier: nil, effort: nil,
            inputPrice: 0, cachedPrice: 0, outputPrice: 0)
        return PilotHTTPTransport(
            model: model, instructions: "Act", tools: [], apiKey: "test",
            baseURL: try #require(URL(string: "http://localhost")), source: server.open)
    }

    private func finished(_ id: String, steered: Bool) -> PilotStreamEvent {
        .responseFinished(id: id, steered: steered, inputTokens: 0, cachedTokens: 0, outputTokens: 0)
    }

    @Test func steeringContinuesAResponseWithoutCalls() async throws {
        let transport = try makeTransport()
        defer { transport.close() }
        var responses = server.responses.makeAsyncIterator()
        var events = transport.events.makeAsyncIterator()

        await #expect(throws: PilotError.self) { try await transport.steer("too early") }
        try await transport.send(.user(text: "first", jpeg: nil))
        let first = try #require(await responses.next())
        try await transport.steer("change")
        first.yield(["type": "response.completed", "response": ["id": "r1"]])
        #expect(try await events.next() == finished("r1", steered: true))

        let second = try #require(await responses.next())
        #expect(server.texts(inRequest: 1) == ["first", "change"])
        second.yield(["type": "response.completed", "response": ["id": "r2"]])
        #expect(try await events.next() == finished("r2", steered: false))
        await #expect(throws: PilotError.self) { try await transport.steer("too late") }
    }

    @Test func steeringWaitsForTheNextSendAfterACall() async throws {
        let transport = try makeTransport()
        defer { transport.close() }
        var responses = server.responses.makeAsyncIterator()
        var events = transport.events.makeAsyncIterator()

        try await transport.send(.user(text: "first", jpeg: nil))
        let first = try #require(await responses.next())
        try await transport.steer("change")
        first.yield([
            "type": "response.output_item.done",
            "item": ["type": "function_call", "call_id": "c1", "name": "act", "arguments": "{}"],
        ])
        first.yield(["type": "response.completed", "response": ["id": "r1"]])
        #expect(try await events.next() == .callFinished(callID: "c1", arguments: "{}"))
        #expect(try await events.next() == finished("r1", steered: false))

        try await transport.send(.user(text: "next", jpeg: nil))
        _ = await responses.next()
        #expect(server.texts(inRequest: 1) == ["first", "function_call", "next", "change"])
    }
}

@MainActor
private final class ScriptedModelServer {
    typealias Response = AsyncThrowingStream<JSON, Error>.Continuation

    let responses: AsyncStream<Response>

    private let opened: AsyncStream<Response>.Continuation
    private var requests: [JSON] = []

    init() {
        (responses, opened) = AsyncStream.makeStream()
    }

    func open(_ body: JSON) -> AsyncThrowingStream<JSON, Error> {
        requests.append(body)
        let (stream, response) = AsyncThrowingStream<JSON, Error>.makeStream()
        opened.yield(response)
        return stream
    }

    func texts(inRequest index: Int) -> [String?] {
        (requests[index]["input"] as? [JSON] ?? []).map {
            ($0["content"] as? [JSON])?.first?["text"] as? String ?? $0["type"] as? String
        }
    }
}
