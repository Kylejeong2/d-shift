import Foundation
import Testing

@testable import DShift

/// Events of one scripted model reply.
enum Reply {
    static func text(_ text: String, index: Int = 0) -> [StreamEvent] {
        [
            .blockStart(index: index, block: ["type": "text", "text": ""]),
            .blockDelta(index: index, delta: ["type": "text_delta", "text": text]),
            .blockStop(index: index),
        ]
    }

    static func tool(_ name: String, id: String = "t1", input: String = "{}", index: Int = 0) -> [StreamEvent] {
        toolStart(name, id: id, index: index) + [
            .blockDelta(index: index, delta: ["type": "input_json_delta", "partial_json": input]),
            .blockStop(index: index),
        ]
    }

    static func toolStart(_ name: String, id: String = "t1", index: Int = 0) -> [StreamEvent] {
        [.blockStart(index: index, block: ["type": "tool_use", "id": id, "name": name, "input": JSON()])]
    }

    static let toolUse: [StreamEvent] = [.stopReason("tool_use")]
}

@MainActor
struct FakeTool: Tool {
    typealias Body = (JSON, (String) -> Void, (String) async -> AppAccess) async throws -> ToolOutput

    var name = "act"
    var needsApproval = false
    var isHidden = false
    var maxCallsPerTurn: Int?
    var required: [String] = []
    var body: Body = { _, _, _ in ToolOutput(text: "done") }

    let description = ""
    var inputSchema: JSON {
        [
            "properties": Dictionary(uniqueKeysWithValues: required.map { ($0, ["type": "string"]) }),
            "required": required,
        ]
    }

    func requiresApproval(for input: JSON) -> Bool { needsApproval }
    func run(_ input: JSON) async throws -> ToolOutput { try await body(input, { _ in }, { _ in .deny }) }
    func run(
        _ input: JSON, progress: @escaping (String) -> Void, requestAccess: @escaping (String) async -> AppAccess
    ) async throws -> ToolOutput {
        try await body(input, progress, requestAccess)
    }
}

/// A real `ChatModel` talking to a scripted model, with its files in a temporary folder.
@MainActor
final class ChatHarness {
    enum Step {
        case reply([StreamEvent])
        case failure([StreamEvent], Error)
        /// Streams these events, then stays open until the turn is cancelled.
        case hang([StreamEvent])
    }

    struct Unscripted: Error {}

    /// Shared, because an `AppTracker` observes the frontmost app and is meant to live as long as the process.
    static let tracker = AppTracker()

    let dir: URL
    var steps: [Step]
    var toolset: [Tool]
    var isAutoModeOn = false
    var memory = "profile"
    private(set) var requests: [[JSON]] = []
    private(set) var history: [String] = []

    init(_ steps: [Step] = [], tools: [Tool] = []) throws {
        self.steps = steps
        toolset = tools
        dir = try TestFS.makeTempDir()
    }

    deinit { TestFS.remove(dir) }

    lazy var services = ChatServices(
        stream: { [weak self] _, messages, _ in self?.respond(to: messages) ?? AsyncThrowingStream { $0.finish() } },
        tools: { [weak self] _ in self?.toolset ?? [] },
        memoryOverview: { [weak self] in self?.memory ?? "" },
        isAutoModeOn: { [weak self] in self?.isAutoModeOn ?? false },
        recordHistory: { [weak self] role, text, _, _ in self?.history.append("\(role): \(text)") },
        archiveDir: dir
    )

    lazy var model = ChatModel(tracker: Self.tracker, services: services)

    private func respond(to messages: [JSON]) -> AsyncThrowingStream<StreamEvent, Error> {
        requests.append(messages)
        Self.expectAcceptable(messages)
        let step = steps.isEmpty ? .failure([], Unscripted()) : steps.removeFirst()
        return AsyncThrowingStream { continuation in
            switch step {
            case .reply(let events):
                events.forEach { continuation.yield($0) }
                continuation.finish()
            case .failure(let events, let error):
                events.forEach { continuation.yield($0) }
                continuation.finish(throwing: error)
            case .hang(let events):
                events.forEach { continuation.yield($0) }
            }
        }
    }

    /// The rules the Messages API enforces with a 400. Breaking one wedges the chat, so every request is checked.
    private static func expectAcceptable(_ messages: [JSON]) {
        #expect(messages.first?["role"] as? String == "user")
        for (index, message) in messages.enumerated() {
            let content = message["content"] as? [JSON] ?? []
            #expect(!content.isEmpty, "message \(index) is empty")
            #expect(!content.contains { $0["type"] as? String == "text" && $0["text"] as? String == "" })
            let calls = content.filter { $0["type"] as? String == "tool_use" }.compactMap { $0["id"] as? String }
            let next = index + 1 < messages.count ? messages[index + 1]["content"] as? [JSON] ?? [] : []
            #expect(Set(calls).isSubset(of: next.compactMap { $0["tool_use_id"] as? String }), "unanswered tool call")
        }
    }

    func send(_ text: String) {
        model.input = text
        model.send()
    }

    /// Sends and waits for the turn, and anything queued behind it, to finish.
    func ask(_ text: String) async throws {
        send(text)
        try await finish()
    }

    func finish() async throws {
        try await waitUntil("the turn finishes") { !self.model.isRunning }
    }

    var calls: [ToolCallEntry] {
        model.entries.compactMap { if case .tool(let call) = $0 { call } else { nil } }
    }

    /// Transcript text, with replies as shown to the user.
    var texts: [String] {
        model.entries.compactMap { if case .text(let entry) = $0 { entry.text } else { nil } }
    }

    /// The tool results in the latest request.
    var results: [JSON] {
        (requests.last ?? []).flatMap { $0["content"] as? [JSON] ?? [] }.filter {
            $0["type"] as? String == "tool_result"
        }
    }

    static func text(of result: JSON?) -> String {
        (result?["content"] as? [JSON])?.first?["text"] as? String ?? result?["content"] as? String ?? ""
    }
}

struct TimedOut: Error {}

/// Polls instead of sleeping for a fixed time, so a slow machine makes a test slower rather than flaky.
/// The limit counts polls, not seconds: a busy machine polls more slowly and so waits longer, while a broken test
/// fails within seconds.
@MainActor
func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
    var pollsLeft = 2_000
    while !condition() {
        guard pollsLeft > 0 else {
            Issue.record("timed out waiting until \(what)")
            throw TimedOut()
        }
        pollsLeft -= 1
        try await Task.sleep(for: .milliseconds(2))
    }
}
