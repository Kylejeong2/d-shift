import Foundation
import Network
import Testing

@testable import DShift

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PilotSocketTransportTests {
    private let server: LoopbackModelServer

    init() throws {
        server = try LoopbackModelServer()
    }

    private func makeTransport() async throws -> PilotSocketTransport {
        let model = PilotModel(
            id: "test", title: "Test", model: "test-model", serviceTier: nil, effort: nil,
            inputPrice: 0, cachedPrice: 0, outputPrice: 0)
        return PilotSocketTransport(
            model: model, instructions: "Act", tools: [], apiKey: "test", url: try await server.start())
    }

    private func finished(_ id: String, steered: Bool = false) -> PilotStreamEvent {
        .responseFinished(id: id, steered: steered, inputTokens: 0, cachedTokens: 0, outputTokens: 0)
    }

    @Test func sendWaitsForWarmupAndHidesItsEvents() async throws {
        let transport = try await makeTransport()
        defer { transport.close() }
        var requests = server.requests.makeAsyncIterator()
        var events = transport.events.makeAsyncIterator()

        try await transport.connect()
        let sending = Task { try await transport.send(.user(text: "hi", jpeg: nil)) }
        let warmup = try decode(await requests.next())
        #expect(warmup["type"] as? String == "response.create")
        #expect(warmup["generate"] as? Bool == false)
        #expect((warmup["input"] as? [JSON])?.isEmpty == true)

        server.respond("warm")
        try await sending.value
        let request = try decode(await requests.next())
        #expect(request["previous_response_id"] as? String == "warm")
        #expect(request["generate"] == nil)
        #expect((request["input"] as? [JSON])?.count == 1)

        server.respond("r1")
        #expect(try await events.next() == .responseStarted(id: "r1"))
        #expect(try await events.next() == finished("r1"))
    }

    @Test func queuedInputWaitsForTheSteeredContinuation() async throws {
        let transport = try await makeTransport()
        defer { transport.close() }
        var requests = server.requests.makeAsyncIterator()
        var events = transport.events.makeAsyncIterator()

        try await transport.connect()
        _ = await requests.next()
        server.respond("warm")
        try await transport.send(.user(text: "first", jpeg: nil))
        _ = await requests.next()
        await #expect(throws: PilotError.self) { try await transport.steer("too early") }

        server.start(response: "r1")
        #expect(try await events.next() == .responseStarted(id: "r1"))
        try await transport.steer("change")
        let steer = try decode(await requests.next())
        #expect(steer["type"] as? String == "response.steer")
        #expect(steer["previous_response_id"] as? String == "r1")
        #expect(steer["input"] as? String == "change")

        let sending = Task { try await transport.send(.user(text: "second", jpeg: nil)) }
        server.send(#"{"type":"response.incomplete","response":{"id":"r1","incomplete_details":{"reason":"steered"}}}"#)
        server.respond("r2")
        #expect(try await events.next() == finished("r1", steered: true))
        #expect(try await events.next() == .responseStarted(id: "r2"))
        #expect(try await events.next() == finished("r2"))
        try await sending.value
        #expect(try decode(await requests.next())["previous_response_id"] as? String == "r2")
    }

    @Test func aSteeredResponseWithAFinishedCallReleasesTheNextSend() async throws {
        let transport = try await makeTransport()
        defer { transport.close() }
        var requests = server.requests.makeAsyncIterator()

        try await transport.connect()
        _ = await requests.next()
        server.respond("warm")
        try await transport.send(.user(text: "first", jpeg: nil))
        _ = await requests.next()

        let sending = Task { try await transport.send(.user(text: "second", jpeg: nil)) }
        server.start(response: "r1")
        server.send(
            #"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"c1","arguments":"{}"}}"#)
        server.send(#"{"type":"response.incomplete","response":{"id":"r1","incomplete_details":{"reason":"steered"}}}"#)
        try await sending.value
        #expect(try decode(await requests.next())["previous_response_id"] as? String == "r1")
    }

    @Test func warmupErrorReachesTheFirstSend() async throws {
        let transport = try await makeTransport()
        defer { transport.close() }
        var requests = server.requests.makeAsyncIterator()

        try await transport.connect()
        _ = await requests.next()
        let sending = Task { try await transport.send(.user(text: "hi", jpeg: nil)) }
        server.send(#"{"type":"error","error":{"message":"no access"}}"#)
        await #expect(throws: PilotError.transport("no access")) { try await sending.value }
    }

    @Test func closeEndsTheStreamAndReleasesTheTransport() async throws {
        var transport: PilotSocketTransport? = try await makeTransport()
        weak var released = transport
        var events = transport?.events.makeAsyncIterator()
        try await transport?.connect()
        transport?.close()
        #expect(try await events?.next() == nil)
        await #expect(throws: PilotError.self) { try await transport?.send(.user(text: "hi", jpeg: nil)) }
        transport = nil
        for _ in 0..<100 where released != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(released == nil)
    }

    private func decode(_ text: String?) throws -> JSON {
        try PilotProtocol.decode(Data(try #require(text).utf8))
    }
}

private final class LoopbackModelServer: @unchecked Sendable {
    let requests: AsyncStream<String>

    private let requestContinuation: AsyncStream<String>.Continuation
    private let listener: NWListener
    private let queue = DispatchQueue(label: "dshift.tests.pilot-socket")
    private var connection: NWConnection?

    init() throws {
        (requests, requestContinuation) = AsyncStream.makeStream()
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        listener = try NWListener(using: parameters, on: .any)
    }

    deinit {
        connection?.cancel()
        listener.cancel()
    }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.connection = connection
            connection.start(queue: self.queue)
            self.receive(from: connection)
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error): continuation.resume(throwing: error)
                default: return
                }
                listener.stateUpdateHandler = nil
            }
            listener.start(queue: queue)
        }
        return try #require(URL(string: "ws://127.0.0.1:\(port)"))
    }

    func start(response id: String) {
        send(#"{"type":"response.created","response":{"id":"\#(id)"}}"#)
    }

    func respond(_ id: String) {
        start(response: id)
        send(#"{"type":"response.completed","response":{"id":"\#(id)"}}"#)
    }

    func send(_ text: String) {
        queue.async { [weak self] in
            let context = NWConnection.ContentContext(
                identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
            self?.connection?.send(
                content: Data(text.utf8), contentContext: context, completion: .contentProcessed { _ in })
        }
    }

    private func receive(from connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, let data, error == nil else { return }
            self.requestContinuation.yield(String(decoding: data, as: UTF8.self))
            self.receive(from: connection)
        }
    }
}
