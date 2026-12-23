import Foundation
import Testing

@testable import DShift

/// Runs the real client against a shell script that speaks just enough of the `codex app-server` protocol.
@MainActor
struct CodexRunnerTests {
    private static let handshake = #"""
        #!/bin/bash
        echo $$ > pid
        read -r line; echo '{"id":1,"result":{}}'
        read -r line; read -r line; echo '{"id":2,"result":{"thread":{"id":"thread-1"}}}'
        read -r line; printf '%s' "$line" > turn.json

        """#

    private static let finish = #"""
        echo '{"method":"item/completed","params":{"item":{"type":"agentMessage","phase":"final_answer","text":"All done."}}}'
        echo '{"method":"turn/completed","params":{"turn":{}}}'
        read -r line

        """#

    private static func ask(_ message: String, method: String = "mcpServer/elicitation/request") throws -> String {
        let request: JSON = ["id": "ask", "method": method, "params": ["message": message]]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        return "echo '\(json)'\nread -r line; printf '%s' \"$line\" > answer.json\n"
    }

    private final class Run {
        let dir: URL
        var asked: [String] = []
        var progress = ""

        init(script: String) throws {
            dir = try TestFS.makeTempDir()
            let path = dir.appendingPathComponent("codex").path
            try TestFS.writeUTF8(script, to: URL(fileURLWithPath: path))
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        }

        deinit { TestFS.remove(dir) }

        @MainActor
        func start(task: String = "Say hi", answering decision: AppAccess = .deny) async throws -> String {
            try await CodexRunner.run(
                task: task, codexPath: dir.appendingPathComponent("codex").path, workDir: dir,
                progress: { self.progress = $0 },
                requestAccess: {
                    self.asked.append($0)
                    return decision
                })
        }

        func json(_ name: String) throws -> JSON {
            let data = try Data(contentsOf: dir.appendingPathComponent(name))
            return try #require(try JSONSerialization.jsonObject(with: data) as? JSON)
        }
    }

    @Test func sendsTheTaskAndReturnsTheAnswer() async throws {
        let run = try Run(script: Self.handshake + "echo 'not json'\n" + Self.finish)
        #expect(try await run.start(task: "Say \"hi\"\nto Sam") == "All done.")
        let params = try run.json("turn.json")["params"] as? JSON
        #expect(params?["threadId"] as? String == "thread-1")
        #expect((params?["input"] as? [JSON])?.first?["text"] as? String == "Say \"hi\"\nto Sam")
    }

    @Test(arguments: [(AppAccess.once, "session" as String?), (.always, "always"), (.deny, nil)])
    func passesTheUsersAppDecisionOn(_ decision: AppAccess, _ persist: String?) async throws {
        let prompt = "Allow Computer Use to use \"Slack\"?"
        let run = try Run(script: Self.handshake + Self.ask(prompt) + Self.finish)
        _ = try await run.start(answering: decision)
        #expect(run.asked == ["Slack"])
        let result = try run.json("answer.json")["result"] as? JSON
        #expect(result?["action"] as? String == (persist == nil ? "decline" : "accept"))
        #expect((result?["_meta"] as? JSON)?["persist"] as? String == persist)
    }

    /// Approving one of these would approve something the card never showed.
    @Test(arguments: [
        "Allow Mail MCP to delete \"Slack\"?", "Allow Computer Use to use \"Slack\"? Also run rm", "Allow it?", "",
    ])
    func declinesOtherPromptsWithoutAsking(_ message: String) async throws {
        let run = try Run(script: Self.handshake + Self.ask(message) + Self.finish)
        _ = try await run.start(answering: .always)
        #expect(run.asked.isEmpty)
        #expect((try run.json("answer.json")["result"] as? JSON)?["action"] as? String == "decline")
    }

    @Test func declinesShellCommands() async throws {
        let request = try Self.ask("", method: "item/commandExecution/requestApproval")
        let run = try Run(script: Self.handshake + request + Self.finish)
        _ = try await run.start(answering: .always)
        #expect(run.asked.isEmpty)
        #expect((try run.json("answer.json")["result"] as? JSON)?["decision"] as? String == "decline")
    }

    @Test(arguments: [
        (#"echo '{"id":1,"error":{"message":"not signed in"}}'; read -r line"#, "not signed in"),
        ("echo 'no license' >&2", "no license"),
    ])
    func reportsWhyCodexFailed(_ ending: String, _ reason: String) async throws {
        let run = try Run(script: "#!/bin/bash\nread -r line\n\(ending)\n")
        let error = await #expect(throws: ToolError.self) { _ = try await run.start() }
        #expect(error?.localizedDescription.contains(reason) == true)
    }

    @Test func cancellingKillsCodexAndItsChildren() async throws {
        let run = try Run(script: Self.handshake + "sleep 600 & echo $! > child\nwait\n")
        let task = Task { try await run.start() }
        let pid = { (name: String) -> pid_t? in
            (try? String(contentsOf: run.dir.appendingPathComponent(name), encoding: .utf8))
                .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        try await waitUntil("Codex starts its child") { pid("child") != nil }
        let processes = try [#require(pid("pid")), #require(pid("child"))]
        // If shutting down is broken, this lets the test fail instead of waiting on Codex forever.
        defer { processes.forEach { kill($0, SIGKILL) } }
        task.cancel()
        try await waitUntil("both processes exit") { processes.allSatisfy { kill($0, 0) != 0 } }
        await #expect(throws: (any Error).self) { _ = try await task.value }
    }
}
