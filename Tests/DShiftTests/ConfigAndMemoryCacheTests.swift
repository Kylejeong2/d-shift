import Testing

@testable import DShift

@Suite(.serialized)
struct ConfigAndMemoryCacheTests {
    private static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1e15
    }

    private static func round(_ value: Double, places: Int = 3) -> Double {
        var factor = 1.0
        for _ in 0..<places { factor *= 10.0 }
        return (value * factor).rounded() / factor
    }

    private static func paddedIndex(_ value: Int) -> String {
        let raw = String(value)
        return String(repeating: "0", count: max(0, 3 - raw.count)) + raw
    }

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
        let cached = Memory.overview(in: dir)
        #expect(cached == first)
        #expect(!cached.contains("people/zoe.md"))

        Memory.invalidateCache()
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

    @Test func benchmarkConfigDotenvLookup() throws {
        let dir = try TestFS.makeTempDir()
        defer { TestFS.remove(dir) }

        let envFile = TestFS.child(".env", in: dir)
        let lines =
            (1...20).map { "KEY_\($0)=\"value_\($0)_abcdefghijklmnopqrstuvwxyz\"" }
            + ["export ANTHROPIC_API_KEY=\"sk-ant-benchmark-key-1234567890\""]
        try TestFS.writeUTF8(lines.joined(separator: "\n"), to: envFile)

        let clock = ContinuousClock()
        let iterations = 1_000

        let uncachedDuration = clock.measure {
            for _ in 0..<iterations {
                Config.clearCache()
                _ = Config.dotenvValue("ANTHROPIC_API_KEY", in: envFile)
            }
        }

        Config.clearCache()
        _ = Config.dotenvValue("ANTHROPIC_API_KEY", in: envFile)
        let cachedDuration = clock.measure {
            for _ in 0..<iterations {
                _ = Config.dotenvValue("ANTHROPIC_API_KEY", in: envFile)
            }
        }

        let uncachedMs = Self.milliseconds(uncachedDuration)
        let cachedMs = Self.milliseconds(cachedDuration)
        let speedup = uncachedMs / max(cachedMs, 0.0001)
        print(
            "[BENCH] Config.dotenvValue x\(iterations): uncached=\(Self.round(uncachedMs))ms cached=\(Self.round(cachedMs))ms speedup=\(Self.round(speedup, places: 2))x"
        )
    }

    @Test func benchmarkMemoryOverview() throws {
        let dir = try TestFS.makeTempDir()
        defer { TestFS.remove(dir) }

        let peopleDir = TestFS.child("people", in: dir, isDirectory: true)
        let projectsDir = TestFS.child("projects", in: dir, isDirectory: true)
        try TestFS.createDirectory(peopleDir)
        try TestFS.createDirectory(projectsDir)

        let profile =
            "# About me\n\n"
            + String(repeating: "- Preference: concise bullet points and direct technical answers.\n", count: 20)
        try TestFS.writeUTF8(profile, to: TestFS.child("me.md", in: dir))

        for i in 0..<75 {
            let tag = Self.paddedIndex(i)
            try TestFS.writeUTF8("# Person \(i)\n", to: TestFS.child("person-\(tag).md", in: peopleDir))
            try TestFS.writeUTF8("# Project \(i)\n", to: TestFS.child("project-\(tag).md", in: projectsDir))
        }

        let clock = ContinuousClock()
        let iterations = 100

        let uncachedDuration = clock.measure {
            for _ in 0..<iterations {
                Memory.invalidateCache()
                _ = Memory.overview(in: dir)
            }
        }

        Memory.invalidateCache()
        _ = Memory.overview(in: dir)
        let cachedDuration = clock.measure {
            for _ in 0..<iterations {
                _ = Memory.overview(in: dir)
            }
        }

        let uncachedMs = Self.milliseconds(uncachedDuration)
        let cachedMs = Self.milliseconds(cachedDuration)
        let speedup = uncachedMs / max(cachedMs, 0.0001)
        print(
            "[BENCH] Memory.overview(150 files) x\(iterations): uncached=\(Self.round(uncachedMs))ms cached=\(Self.round(cachedMs))ms speedup=\(Self.round(speedup, places: 2))x"
        )
    }

    @Test @MainActor func benchmarkMultiTurnPayloadSize() throws {
        let dir = try TestFS.makeTempDir()
        defer { TestFS.remove(dir) }

        let peopleDir = TestFS.child("people", in: dir, isDirectory: true)
        let projectsDir = TestFS.child("projects", in: dir, isDirectory: true)
        try TestFS.createDirectory(peopleDir)
        try TestFS.createDirectory(projectsDir)

        let profile =
            "# About me\n\n"
            + String(repeating: "- Preference: concise bullet points and direct technical answers.\n", count: 20)
        try TestFS.writeUTF8(profile, to: TestFS.child("me.md", in: dir))

        for i in 0..<75 {
            let tag = Self.paddedIndex(i)
            try TestFS.writeUTF8("# Person \(i)\n", to: TestFS.child("person-\(tag).md", in: peopleDir))
            try TestFS.writeUTF8("# Project \(i)\n", to: TestFS.child("project-\(tag).md", in: projectsDir))
        }

        Memory.invalidateCache()
        let overview = Memory.overview(in: dir)
        let turns = 10

        var unoptimizedBytes = 0
        var optimizedBytes = 0
        var lastSent: String?

        for turn in 1...turns {
            let question = "Follow-up question number \(turn) about the current window."
            let alwaysFull = ChatModel.formatUserContent(
                question: question,
                app: "Xcode",
                windowTitle: "DShift",
                memoryOverview: overview,
                lastSentMemoryOverview: nil
            )
            let deduplicated = ChatModel.formatUserContent(
                question: question,
                app: "Xcode",
                windowTitle: "DShift",
                memoryOverview: overview,
                lastSentMemoryOverview: lastSent
            )
            lastSent = overview
            unoptimizedBytes += alwaysFull.utf8.count
            optimizedBytes += deduplicated.utf8.count
        }

        let reductionPct = Double(unoptimizedBytes - optimizedBytes) / Double(unoptimizedBytes) * 100.0
        print(
            "[BENCH] 10-turn payload: before=\(unoptimizedBytes) bytes (~\(unoptimizedBytes / 4) tokens) after=\(optimizedBytes) bytes (~\(optimizedBytes / 4) tokens) reduction=\(Self.round(reductionPct, places: 1))%"
        )
        #expect(optimizedBytes < unoptimizedBytes)
    }
}
