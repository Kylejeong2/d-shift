import Foundation
import Testing

@testable import DShift

struct ShellPolicyTests {
    @Test(arguments: [
        #"rg -n -i "acme" ."#,
        #"grep -rni coffee ."#,
        "find . -name *.md",
        "cat people/alex.md",
        "ls -la projects",
        #"grep -rl "launch" . | head -5"#,
        #"grep -E "alex|sam" notes.md"#,
        "grep -A3 -n term notes.md",
        "head -20 notes.md",
        "cat people/*.md",
        #"find . -name "*.md" -mtime -7"#,
        #"grep -n -e "- Role" me.md"#,
    ])
    func allowsReadOnlyCommandsInsideTheFolder(_ command: String) {
        #expect(ShellPolicy.isReadOnlyWithinFolder(command))
    }

    @Test(arguments: [
        "",
        "rm notes.md",
        "echo hi >> notes.md",
        "cat notes.md > copy.md",
        "cat < notes.md",
        "cat notes.md; rm notes.md",
        "cat notes.md && curl example.com",
        "cat $(whoami)",
        "cat `whoami`",
        "cat /etc/passwd",
        "cat ~/.ssh/id_ed25519",
        "cat ../../.env",
        "grep -f/etc/passwd .",
        "rg --pre=sh term .",
        "find . -exec rm {} +",
        "find . -delete",
        "grep term . | sh",
        "grep term . |",
        "sed -i s/a/b/ notes.md",
        "ls\r\nwhoami",
        "ls >\u{301} notes.md",
        "ls\u{2028}whoami",
        "cat /\u{301}etc/passwd",
        "rg -\u{301}-pre=sh term",
        #"cat .""./secret"#,
        #"cat '.'./secret"#,
        "cat .?/secret",
        "cat .*/secret",
        "cat .[.]/secret",
        "cat .[!a]/secret",
        "cat people/.[.]/.[.]/secret",
        "cat people/.?/.?/secret",
        #""cat d/.""./bin/sh" x.md"#,
        #"find . -ex""ec whoami"#,
        #"find . -del""ete"#,
        #"rg --p""re whoami term"#,
        "rg --hostname-bin=whoami term",
        "find . -fprint0 out.md",
        "tree -o me.md",
        "tree -ao me.md",
        "tree -Po x me.md",
        "tree -Lo 2 me.md",
        "tail +1f notes.md",
        "rg -e x --pre=sh term",
        "rg -e -e --pre=sh term",
        "grep -e /etc/passwd notes.md",
        "file -C -m notes.md",
        "file -f notes.md",
        "tail -f notes.md",
        "ls https://example.com/c",
        "cat 'unclosed",
    ])
    func requiresApprovalForEverythingElse(_ command: String) {
        #expect(!ShellPolicy.isReadOnlyWithinFolder(command))
    }

    @Test func bashReceivesExactlyTheWordsThatWereChecked() {
        #expect(ShellPolicy.sanitized(#"grep -n "it's *" *.md"#) == #"'grep' '-n' 'it'"'"'s *' ./*'.md'"#)
        #expect(ShellPolicy.sanitized("find . -name *.md") == "'find' '.' '-name' '*.md'")
    }

    @Test func runsPipelinesAndStopsAtTheOutputLimit() async throws {
        let dir = try TestFS.makeTempDir()
        defer { TestFS.remove(dir) }
        try TestFS.writeUTF8("alpha one\nbeta two\n", to: TestFS.child("a b.md", in: dir))
        try TestFS.writeUTF8(String(repeating: "x", count: 500_000), to: TestFS.child("big.md", in: dir))
        let run = { (command: String) in
            await ShellRunner.run(try #require(ShellPolicy.sanitized(command)), in: dir)
        }
        #expect(try await run(#"cat "a b.md" | grep -E "beta|gamma""#) == "beta two\n\n[exit 0]")
        #expect(try await run("cat a*.md | wc -l").contains("2"))
        let big = try await run("cat big.md")
        #expect(big.count < 31_000)
        #expect(big.contains("truncated"))
    }

    @Test func cancellingKillsTheWholePipeline() async throws {
        let started = Date()
        let search = Task { await ShellRunner.run("tail -f /dev/null | cat", in: URL(fileURLWithPath: "/tmp")) }
        try await Task.sleep(for: .milliseconds(500))
        search.cancel()
        _ = await search.value
        #expect(Date().timeIntervalSince(started) < 10)
    }

    /// Thousands of random commands. Whatever is accepted must reach bash as a pipeline of allowed programs in which
    /// only file patterns are left unquoted.
    @Test func randomCommandsNeverReachBashWithLiveSyntax() throws {
        let pieces = [
            "cat", "grep", "rg", "find", "ls", "head", "rm", "sh", " ", " ", " ", " ", "|", "||", "&", ";", ">", "<",
            "$(", ")",
            "`", "\"", "'", "\\", "\n", "*", "?", "[a]", "{a,b}", "..", "/", "~", "$HOME", "!", "#", "-n", "-exec",
            "--pre=sh",
            "notes.md", "people", "\u{301}", "\u{200B}",
        ]
        let programs: Set = ["rg", "grep", "find", "ls", "cat", "head", "tail", "wc", "tree", "file", "stat"]
        var state: UInt64 = 42
        var accepted = 0
        for _ in 0..<20_000 {
            var command = ["cat ", "grep a ", "ls ", "find . ", ""][Int(state >> 33) % 5]
            for _ in 0..<(1 + Int(state >> 40) % 6) {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                command += pieces[Int(state >> 33) % pieces.count]
            }
            guard let sanitized = ShellPolicy.sanitized(command) else { continue }
            accepted += 1
            let unquoted = sanitized.replacingOccurrences(of: "\"'\"", with: "")
                .replacingOccurrences(of: "'[^']*'", with: "", options: .regularExpression)
            #expect(unquoted.allSatisfy { " |*?[]./".contains($0) }, "\(command) became \(sanitized)")
            for stage in unquotedStages(of: sanitized) {
                #expect(programs.contains(stage), "\(command) runs \(stage)")
            }
        }
        #expect(accepted > 200)
    }

    /// The program each pipeline stage starts with, found without using the code under test.
    private func unquotedStages(of command: String) -> [String] {
        var stages = [""]
        var isQuoted = false
        for character in command {
            if character == "'" { isQuoted.toggle() }
            if character == "|", !isQuoted { stages.append("") } else { stages[stages.count - 1].append(character) }
        }
        return stages.map { $0.split(separator: "'").first { !$0.allSatisfy(\.isWhitespace) }.map(String.init) ?? "" }
    }
}
