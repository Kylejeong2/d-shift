#if DEBUG
    import Foundation
    import Network

    /// A loopback stand-in for the Responses WebSocket, so the whole pipeline runs without a model or a key.
    final class PilotScriptServer: @unchecked Sendable {
        struct Turn: Sendable {
            var arguments: String?
            var text: String?
            var trailingDelay: Duration = .zero
        }

        private let queue = DispatchQueue(label: "pilot.script-server")
        private let listener: NWListener
        private let script: @Sendable (Int, String) -> Turn
        private var connections: [NWConnection] = []
        private var step = 0
        private var lastSeen = ""
        private var responseCount = 0
        private var completedAt: [ContinuousClock.Instant] = []
        private var steers: [String] = []
        private var halts: [String] = []

        init(script: @escaping @Sendable (Int, String) -> Turn) throws {
            self.script = script
            let parameters = NWParameters.tcp
            let socket = NWProtocolWebSocket.Options()
            socket.autoReplyPing = true
            socket.maximumMessageSize = 32 << 20
            parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
        }

        var haltReasons: [String] { queue.sync { halts } }
        var steeringMessages: [String] { queue.sync { steers } }
        var completions: [ContinuousClock.Instant] { queue.sync { completedAt } }

        func start() async throws -> URL {
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                self.connections.append(connection)
                connection.start(queue: self.queue)
                self.receive(on: connection)
            }
            let (states, continuation) = AsyncStream.makeStream(of: NWListener.State.self)
            listener.stateUpdateHandler = { continuation.yield($0) }
            listener.start(queue: queue)
            for await state in states {
                if case .failed(let error) = state { throw error }
                if case .ready = state { break }
            }
            guard let url = URL(string: "ws://127.0.0.1:\(listener.port?.rawValue ?? 0)/v1/responses") else {
                throw PilotError.transport("no loopback port")
            }
            return url
        }

        func stop() {
            queue.sync {
                connections.forEach { $0.cancel() }
                connections = []
                listener.cancel()
            }
        }

        private func receive(on connection: NWConnection) {
            connection.receiveMessage { [weak self] data, _, _, error in
                guard let self, error == nil else { return }
                if let data, let request = (try? JSONSerialization.jsonObject(with: data)) as? JSON {
                    self.answer(request, on: connection)
                }
                self.receive(on: connection)
            }
        }

        private func answer(_ request: JSON, on connection: NWConnection) {
            if request["type"] as? String == "response.steer" {
                steers.append(request["input"] as? String ?? "")
                send(["type": "response.steer.accepted"], on: connection)
                return
            }
            responseCount += 1
            let id = "resp_\(responseCount)"
            send(["type": "response.created", "response": ["id": id]], on: connection)
            guard request["generate"] as? Bool != false else { return complete(id, on: connection) }

            step += 1
            let input = (try? JSONSerialization.data(withJSONObject: request["input"] ?? [])) ?? Data()
            let seen = Self.texts(in: input)
            halts += seen.split(separator: "\n").filter { $0.hasPrefix("Stopped here") }.map(String.init)
            if !seen.contains(PilotPrompt.unchanged) { lastSeen = seen }
            let turn = script(step, seen.replacingOccurrences(of: PilotPrompt.unchanged, with: lastSeen))
            if let text = turn.text {
                send(["type": "response.output_text.delta", "delta": text], on: connection)
            }
            guard let arguments = turn.arguments else { return complete(id, on: connection) }
            let item = "fc_\(responseCount)"
            let call = "call_\(responseCount)"
            send(
                [
                    "type": "response.output_item.added",
                    "item": ["type": "function_call", "id": item, "call_id": call, "name": PilotPrompt.toolName],
                ], on: connection)
            for start in stride(from: 0, to: arguments.count, by: 12) {
                let lower = arguments.index(arguments.startIndex, offsetBy: start)
                let upper = arguments.index(lower, offsetBy: 12, limitedBy: arguments.endIndex) ?? arguments.endIndex
                send(
                    [
                        "type": "response.function_call_arguments.delta", "item_id": item,
                        "delta": String(arguments[lower..<upper]),
                    ], on: connection)
            }
            let seconds = PilotMetrics.milliseconds(turn.trailingDelay) / 1000
            queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
                self?.send(
                    [
                        "type": "response.output_item.done",
                        "item": [
                            "type": "function_call", "id": item, "call_id": call, "name": PilotPrompt.toolName,
                            "arguments": arguments,
                        ],
                    ], on: connection)
                self?.complete(id, on: connection)
            }
        }

        private func complete(_ id: String, on connection: NWConnection) {
            completedAt.append(.now)
            send(
                [
                    "type": "response.completed",
                    "response": ["id": id, "status": "completed", "usage": ["input_tokens": 0, "output_tokens": 0]],
                ], on: connection)
        }

        private func send(_ event: JSON, on connection: NWConnection) {
            guard let data = try? JSONSerialization.data(withJSONObject: event) else { return }
            let context = NWConnection.ContentContext(
                identifier: "event", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
            connection.send(content: data, contentContext: context, completion: .idempotent)
        }

        private static func texts(in data: Data) -> String {
            var found: [String] = []
            func visit(_ value: Any) {
                if let object = value as? JSON {
                    for (key, child) in object {
                        if ["text", "output", "content"].contains(key), let text = child as? String {
                            found.append(text)
                        } else {
                            visit(child)
                        }
                    }
                } else if let list = value as? [Any] {
                    list.forEach(visit)
                }
            }
            if let value = try? JSONSerialization.jsonObject(with: data) { visit(value) }
            return found.joined(separator: "\n")
        }
    }
#endif
