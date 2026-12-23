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
}
