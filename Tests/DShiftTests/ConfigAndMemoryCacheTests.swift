import Testing

@testable import DShift

@Suite(.serialized)
struct ConfigAndMemoryCacheTests {

    @Test func configDotenvParsingAndCaching() throws {
        let dir = try TestFS.makeTempDir()
        defer { TestFS.remove(dir) }

        let envFile = TestFS.child(".env", in: dir)
        let initial = """
            # comment
            export ANTHROPIC_API_KEY="sk-ant-initial"
            OPENAI_API_KEY='sk-openai-initial'
            DSHIFT_MODEL_EFFORT=high
            EMPTY_KEY=
            """
        try TestFS.writeUTF8(initial, to: envFile)

        Config.clearCache()
        #expect(Config.dotenvValue("ANTHROPIC_API_KEY", in: envFile) == "sk-ant-initial")
        #expect(Config.dotenvValue("OPENAI_API_KEY", in: envFile) == "sk-openai-initial")
        #expect(Config.dotenvValue("DSHIFT_MODEL_EFFORT", in: envFile) == "high")
        #expect(Config.dotenvValue("EMPTY_KEY", in: envFile) == nil)
        #expect(Config.dotenvValue("MISSING_KEY", in: envFile) == nil)

        #expect(Config.dotenvValue("ANTHROPIC_API_KEY", in: envFile) == "sk-ant-initial")

        let updated = """
            export ANTHROPIC_API_KEY="sk-ant-updated-longer-value"
            DSHIFT_MODEL_EFFORT=low
            """
        try TestFS.writeUTF8(updated, to: envFile)
        #expect(Config.dotenvValue("ANTHROPIC_API_KEY", in: envFile) == "sk-ant-updated-longer-value")
        #expect(Config.dotenvValue("DSHIFT_MODEL_EFFORT", in: envFile) == "low")
        #expect(Config.dotenvValue("OPENAI_API_KEY", in: envFile) == nil)

        Config.clearCache()
        #expect(Config.dotenvValue("ANTHROPIC_API_KEY", in: envFile) == "sk-ant-updated-longer-value")
    }

    @Test func memoryOverviewCachingAndInvalidation() throws {
        let dir = try TestFS.makeTempDir()
        defer { TestFS.remove(dir) }

        let peopleDir = TestFS.child("people", in: dir, isDirectory: true)
        let projectsDir = TestFS.child("projects", in: dir, isDirectory: true)
        try TestFS.createDirectory(peopleDir)
        try TestFS.createDirectory(projectsDir)

        try TestFS.writeUTF8("# About me\n- Name: Alex\n", to: TestFS.child("me.md", in: dir))
        try TestFS.writeUTF8("# Notes\n", to: TestFS.child("notes.md", in: dir))
        try TestFS.writeUTF8("# Sam\n", to: TestFS.child("sam.md", in: peopleDir))
        try TestFS.writeUTF8("# Alpha\n", to: TestFS.child("alpha.md", in: projectsDir))
        try TestFS.writeUTF8("ignored", to: TestFS.child("scratch.txt", in: dir))

        Memory.invalidateCache()
        let first = Memory.overview(in: dir)
        #expect(first.contains("# About me\n- Name: Alex"))
        #expect(first.contains("me.md\nnotes.md\npeople/sam.md\nprojects/alpha.md"))
        #expect(!first.contains("scratch.txt"))

        try TestFS.writeUTF8("# Zoe\n", to: TestFS.child("zoe.md", in: peopleDir))
        let refreshed = Memory.overview(in: dir)
        #expect(refreshed.contains("people/zoe.md"))

        try TestFS.writeUTF8("# About me\n- Name: Alex Chen\n- Role: Engineer\n", to: TestFS.child("me.md", in: dir))
        let afterProfileEdit = Memory.overview(in: dir)
        #expect(afterProfileEdit.contains("Alex Chen"))
    }

    @Test @MainActor func chatModelOmitsUnchangedMemoryAcrossTurns() {
        let overview1 = "## me.md\n# About me\n\n## Files\nme.md\nnotes.md"
        let overview2 = "## me.md\n# About me\n- Role: Designer\n\n## Files\nme.md\nnotes.md\npeople/sam.md"

        let turn1 = ChatModel.formatUserContent(
            question: "What am I looking at?",
            app: "Safari",
            windowTitle: "Docs",
            memoryOverview: overview1,
            lastSentMemoryOverview: nil
        )
        #expect(turn1.contains("<context app=\"Safari\" window=\"Docs\" />"))
        #expect(turn1.contains("<memory>\n\(overview1)\n</memory>"))
        #expect(turn1.hasSuffix("What am I looking at?"))

        let turn2 = ChatModel.formatUserContent(
            question: "Tell me more",
            app: "Safari",
            windowTitle: "Docs",
            memoryOverview: overview1,
            lastSentMemoryOverview: overview1
        )
        #expect(turn2.contains("<context app=\"Safari\" window=\"Docs\" />"))
        #expect(!turn2.contains("<memory>"))
        #expect(turn2.hasSuffix("Tell me more"))

        let turn3 = ChatModel.formatUserContent(
            question: "Update my bio",
            app: "Notes",
            windowTitle: "Bio",
            memoryOverview: overview2,
            lastSentMemoryOverview: overview1
        )
        #expect(turn3.contains("<context app=\"Notes\" window=\"Bio\" />"))
        #expect(turn3.contains("<memory>\n\(overview2)\n</memory>"))
        #expect(turn3.hasSuffix("Update my bio"))
    }

    @Test func dotenvEdgeCases() throws {
        let dir = try TestFS.makeTempDir()
        defer { TestFS.remove(dir) }
        let file = TestFS.child(".env", in: dir)
        #expect(Config.dotenvValue("A", in: file) == nil)
        try TestFS.writeUTF8("A=x=y==\r\nB= spaced \r\nA=second\r\n#C=off\n=bad\nnoequals\nD=\"\"", to: file)
        #expect(Config.dotenvValue("A", in: file) == "x=y==")
        #expect(Config.dotenvValue("B", in: file) == "spaced")
        #expect(Config.dotenvValue("C", in: file) == nil)
        #expect(Config.dotenvValue("D", in: file) == nil)
    }
}
