import Foundation

@MainActor
final class PilotSocketTransport: PilotTransport {
    nonisolated static let endpoint = URL(string: "wss://api.openai.com/v1/responses")!

    let events: AsyncThrowingStream<PilotStreamEvent, Error>
    let supportsSteering = true

    private let continuation: AsyncThrowingStream<PilotStreamEvent, Error>.Continuation
    private let model: PilotModel
    private let instructions: String
    private let tools: [JSON]
    private let apiKey: String
    private let url: URL

    private var socket: URLSessionWebSocketTask?
    private var receiver: Task<Void, Never>?
    private var pinger: Task<Void, Never>?
    private var isAwaitingPong = false
    private var failure: PilotError?
    private var isWarmingUp = false
    private var isBusy = false
    private var hasFinishedCall = false
    private var waiters: [CheckedContinuation<Void, Error>] = []
    private var calls: [String: String] = [:]
    private var runningID: String?
    private var finishedID: String?

    init(
        model: PilotModel, instructions: String, tools: [JSON], apiKey: String,
        url: URL = PilotSocketTransport.endpoint
    ) {
        (events, continuation) = AsyncThrowingStream.makeStream()
        self.model = model
        self.instructions = instructions
        self.tools = tools
        self.apiKey = apiKey
        self.url = url
    }

    deinit {
        receiver?.cancel()
        pinger?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        continuation.finish()
    }

    func connect() async throws {
        if let failure { throw failure }
        guard socket == nil else { return }

        var request = URLRequest(url: url)
        request.timeoutInterval = 3600
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let socket = URLSession.shared.webSocketTask(with: request)
        socket.maximumMessageSize = 16 * 1024 * 1024
        self.socket = socket
        isWarmingUp = true
        isBusy = true
        socket.resume()
        receiver = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await socket.receive()
                    guard let self else { return }
                    try self.handle(message)
                } catch {
                    self?.fail(error)
                    return
                }
            }
        }

        pinger = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled else { return }
                self?.ping(socket)
            }
        }

        var warmup = create(input: [])
        warmup["generate"] = false
        try await transmit(warmup)
    }

    func send(_ input: PilotInput) async throws {
        try await acquireTurn()
        guard !Task.isCancelled else {
            releaseTurn()
            throw CancellationError()
        }
        try await transmit(create(input: PilotProtocol.items(for: input)))
    }

    func steer(_ text: String) async throws {
        if let failure { throw failure }
        guard let runningID else { throw PilotError.transport("No response is running to steer.") }
        try await transmit(PilotProtocol.steer(text, responseID: runningID))
    }

    func close() {
        end(PilotError.transport("The model connection is closed."), streamError: nil)
    }

    private func ping(_ socket: URLSessionWebSocketTask) {
        guard !isAwaitingPong else {
            fail(PilotError.transport("The model connection stopped responding."))
            return
        }
        isAwaitingPong = true
        socket.sendPing { [weak self] error in
            guard error == nil else { return }
            Task { @MainActor [weak self] in self?.isAwaitingPong = false }
        }
    }

    private func create(input: [JSON]) -> JSON {
        var body = PilotProtocol.request(
            model: model, instructions: instructions, tools: tools, input: input, previousResponseID: finishedID)
        body["type"] = "response.create"
        return body
    }

    private func transmit(_ body: JSON) async throws {
        if let failure { throw failure }
        guard let socket else { throw PilotError.transport("The model connection is not open.") }
        do {
            let text = String(decoding: try PilotProtocol.encode(body), as: UTF8.self)
            try await socket.send(.string(text))
        } catch {
            throw fail(error)
        }
    }

    private func acquireTurn() async throws {
        if let failure { throw failure }
        guard socket != nil else { throw PilotError.transport("The model connection is not open.") }
        guard isBusy else {
            isBusy = true
            return
        }
        try await withCheckedThrowingContinuation { waiters.append($0) }
    }

    private func releaseTurn() {
        if waiters.isEmpty {
            isBusy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    private func handle(_ message: URLSessionWebSocketTask.Message) throws {
        guard failure == nil else { return }
        let data: Data
        switch message {
        case .string(let text): data = Data(text.utf8)
        case .data(let bytes): data = bytes
        @unknown default: return
        }

        for event in try PilotProtocol.events(from: PilotProtocol.decode(data), calls: &calls) {
            let isWarmupEvent = isWarmingUp
            switch event {
            case .responseStarted(let id):
                if !isWarmingUp { runningID = id }
                hasFinishedCall = false
            case .callFinished:
                hasFinishedCall = true
            case .responseFinished(let id, let steered, _, _, _):
                finishedID = id
                runningID = nil
                isWarmingUp = false
                if !steered || hasFinishedCall { releaseTurn() }
            default:
                break
            }
            if !isWarmupEvent { continuation.yield(event) }
        }
    }

    @discardableResult
    private func fail(_ error: Error) -> PilotError {
        if let failure { return failure }
        let status = (socket?.response as? HTTPURLResponse)?.statusCode ?? 101
        let reason: PilotError
        if let error = error as? PilotError {
            reason = error
        } else if status == 401 || status == 403 {
            reason = .transport("The model server refused the API key (HTTP \(status)).")
        } else if status != 101 {
            reason = .transport("The model server refused the connection (HTTP \(status)).")
        } else {
            reason = .transport("The model connection was lost: \(error.localizedDescription)")
        }
        end(reason, streamError: reason)
        return reason
    }

    private func end(_ reason: PilotError, streamError: PilotError?) {
        guard failure == nil else { return }
        failure = reason
        runningID = nil
        receiver?.cancel()
        receiver = nil
        pinger?.cancel()
        pinger = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        continuation.finish(throwing: streamError)
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume(throwing: reason) }
    }
}
