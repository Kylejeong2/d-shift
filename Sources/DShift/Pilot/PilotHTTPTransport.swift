import Foundation

@MainActor
final class PilotHTTPTransport: PilotTransport {
    typealias EventSource = @MainActor (_ body: JSON) -> AsyncThrowingStream<JSON, Error>

    let events: AsyncThrowingStream<PilotStreamEvent, Error>
    let supportsSteering = true

    private let continuation: AsyncThrowingStream<PilotStreamEvent, Error>.Continuation
    private let inputs: AsyncStream<PilotInput>
    private let inputContinuation: AsyncStream<PilotInput>.Continuation
    private let model: PilotModel
    private let instructions: String
    private let tools: [JSON]
    private let source: EventSource

    private var worker: Task<Void, Never>?
    private var history: [JSON] = []
    private var steers: [String] = []
    private var activeTurns = 0
    private var failure: PilotError?

    init(
        model: PilotModel, instructions: String, tools: [JSON], apiKey: String, baseURL: URL,
        source: EventSource? = nil
    ) {
        (events, continuation) = AsyncThrowingStream.makeStream()
        (inputs, inputContinuation) = AsyncStream.makeStream()
        self.model = model
        self.instructions = instructions
        self.tools = tools
        if let source {
            self.source = source
        } else {
            let endpoint = baseURL.appendingPathComponent("responses")
            self.source = { PilotHTTPTransport.serverEvents($0, from: endpoint, apiKey: apiKey) }
        }
    }

    deinit {
        worker?.cancel()
        inputContinuation.finish()
        continuation.finish()
    }

    func connect() async throws {
        if let failure { throw failure }
        guard worker == nil else { return }
        worker = Task { [weak self, inputs] in
            for await input in inputs { await self?.run(input) }
        }
    }

    func send(_ input: PilotInput) async throws {
        try await connect()
        activeTurns += 1
        inputContinuation.yield(input)
    }

    func steer(_ text: String) async throws {
        if let failure { throw failure }
        guard activeTurns > 0 else { throw PilotError.transport("No response is running to steer.") }
        steers.append(text)
    }

    func close() {
        end(PilotError.transport("The model connection is closed."), streamError: nil)
    }

    private func run(_ input: PilotInput) async {
        guard failure == nil else { return }
        var items = PilotProtocol.items(for: input)
        do {
            while try await respond(to: items) { items = [] }
        } catch {
            let reason =
                error as? PilotError
                ?? .transport("The model connection was lost: \(error.localizedDescription)")
            end(reason, streamError: reason)
        }
    }

    private func respond(to items: [JSON]) async throws -> Bool {
        let steered = steers.flatMap { PilotProtocol.items(for: .user(text: $0, jpeg: nil)) }
        steers = []
        history = PilotProtocol.keepingNewestImages(2, in: history + items + steered)
        var body = PilotProtocol.request(model: model, instructions: instructions, tools: tools, input: history)
        body["stream"] = true

        var calls: [String: String] = [:]
        var hasFinishedCall = false
        for try await event in source(body) {
            guard failure == nil else { return false }
            if let item = PilotProtocol.historyItem(from: event) { history.append(item) }
            for parsed in try PilotProtocol.events(from: event, calls: &calls) {
                if case .callFinished = parsed { hasFinishedCall = true }
                guard case .responseFinished(let id, _, let input, let cached, let output) = parsed else {
                    continuation.yield(parsed)
                    continue
                }
                let continues = !hasFinishedCall && !steers.isEmpty
                if !continues { activeTurns -= 1 }
                continuation.yield(
                    .responseFinished(
                        id: id, steered: continues, inputTokens: input, cachedTokens: cached, outputTokens: output))
                return continues
            }
        }
        throw PilotError.transport("The model connection ended before the response did.")
    }

    private func end(_ reason: PilotError, streamError: PilotError?) {
        guard failure == nil else { return }
        failure = reason
        worker?.cancel()
        worker = nil
        history = []
        steers = []
        inputContinuation.finish()
        continuation.finish(throwing: streamError)
    }

    private static func serverEvents(
        _ body: JSON, from url: URL, apiKey: String
    ) -> AsyncThrowingStream<JSON, Error> {
        ServerSentEvents.stream(
            {
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                request.httpBody = try PilotProtocol.encode(body)
                return request
            },
            httpError: { status, body in
                let message = (try? PilotProtocol.decode(Data(body.utf8))).flatMap(PilotProtocol.errorMessage)
                let detail = message.map { ": \($0.prefix(300))" } ?? "."
                return PilotError.transport("The model server returned HTTP \(status)\(detail)")
            },
            parse: { line in try PilotProtocol.decode(line: line).map { [$0] } ?? [] }
        )
    }
}
