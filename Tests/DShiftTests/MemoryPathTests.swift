import Foundation
import Testing

@testable import DShift

struct MemoryPathTests {
    private let root = "/tmp/dshift-memory-tests"

    @Test(arguments: ["me.md", "notes.md", "people/alex-chen.md", "projects/q3/launch.md", "./people/sam.md"])
    func acceptsMarkdownInsideTheFolder(_ path: String) throws {
        let resolved = try #require(MemoryPath.resolve(path, inRoot: root))
        #expect(resolved.hasPrefix(root + "/"))
    }

    @Test(arguments: [
        "", "/etc/passwd.md", "~/notes.md", "../escape.md", "people/../../escape.md", "notes.txt", "people/",
        "script.sh", "https://example.com/c/secret.md",
    ])
    func rejectsEverythingElse(_ path: String) {
        #expect(MemoryPath.resolve(path, inRoot: root) == nil)
    }

    @Test func rejectsSymlinksOutOfTheFolder() throws {
        let dir = try TestFS.makeTempDir()
        defer { TestFS.remove(dir) }
        let memory = TestFS.child("memory", in: dir, isDirectory: true)
        let sibling = TestFS.child("memory-backup", in: dir, isDirectory: true)
        try TestFS.createDirectory(memory)
        try TestFS.createDirectory(sibling)
        let outside = TestFS.child("outside.md", in: dir)
        try TestFS.writeUTF8("private", to: outside)
        try FileManager.default.createSymbolicLink(at: TestFS.child("link", in: memory), withDestinationURL: sibling)
        try FileManager.default.createSymbolicLink(at: TestFS.child("note.md", in: memory), withDestinationURL: outside)

        #expect(MemoryPath.resolve("link/x.md", inRoot: memory.path) == nil)
        #expect(MemoryPath.resolve("link/new/x.md", inRoot: memory.path) == nil)
        #expect(MemoryPath.resolve("note.md", inRoot: memory.path) == nil)
        #expect(MemoryPath.resolve("new/x.md", inRoot: memory.path) != nil)
    }
}
