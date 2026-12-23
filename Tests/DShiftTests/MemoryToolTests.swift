import Foundation
import Testing

@testable import DShift

@MainActor
struct MemoryToolTests {
    private func withMemory(_ body: (URL) async throws -> Void) async throws {
        let dir = try TestFS.makeTempDir()
        defer { TestFS.remove(dir) }
        try await body(dir)
    }

    private func contents(_ file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }

    @Test func createsAppendsAndReplaces() async throws {
        try await withMemory { dir in
            let tool = MemoryWriteTool(directory: dir)
            let file = TestFS.child("people/sam.md", in: dir)
            _ = try await tool.run(["path": "people/sam.md", "content": "# Sam"])
            _ = try await tool.run(["path": "people/sam.md", "content": "- Designer"])
            #expect(contents(file) == "# Sam\n- Designer")
            _ = try await tool.run(["path": "people/sam.md", "content": "new", "mode": "replace"])
            #expect(contents(file) == "new")
        }
    }

    @Test func savesDisarmedLinksAsRealOnes() async throws {
        try await withMemory { dir in
            let link = "https://example.com/doc"
            _ = try await MemoryWriteTool(directory: dir).run([
                "path": "notes.md", "content": FetchableLinks.disarmed(in: link),
            ])
            #expect(contents(TestFS.child("notes.md", in: dir)) == link)
        }
    }

    @Test(arguments: ["../out.md", "/tmp/out.md", "notes.txt", ""])
    func refusesToWriteOutsideTheFolder(_ path: String) async throws {
        try await withMemory { dir in
            await #expect(throws: ToolError.self) {
                _ = try await MemoryWriteTool(directory: dir).run(["path": path, "content": "x"])
            }
            let written = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            #expect(written.isEmpty)
        }
    }

    @Test func searchesInsideTheFolderOnly() async throws {
        try await withMemory { dir in
            try TestFS.writeUTF8("likes coffee\n", to: TestFS.child("me.md", in: dir))
            let tool = MemorySearchTool(directory: dir)
            let found = try await tool.run(["command": "grep -rn coffee ."])
            #expect(found.text.contains("likes coffee"))
            for command in ["cat ../secret", "rm me.md", ""] {
                await #expect(throws: ToolError.self) { _ = try await tool.run(["command": command]) }
            }
        }
    }
}
