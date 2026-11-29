import SwiftUI
import Testing

@testable import DShift

struct StreamingRenderTests {
    private static func makeSampleReply() -> String {
        """
        Here is a detailed breakdown of the **streaming transcript** architecture and why *repeated parsing* causes frame drops on `@MainActor`.

        First, let's inspect the `MessageSegment.split` helper and how it handles fenced blocks across **multiple paragraphs** with `inline code`, [links](https://example.com), and _emphasis_.

        ```swift
        struct TranscriptPipeline {
            let entries: [String]

            func render(limit: Int) -> [String] {
                entries.prefix(limit).map { entry in
                    entry.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        ```

        When tokens stream at 60Hz, every revealed frame updates the published `text` string and increments `scroll.tick`. Re-parsing the entire buffer from byte zero makes each frame do `O(N)` work, so the whole reply takes `O(N^2)` work on the main thread.

        Consider a second code block that shows the **incremental** state machine:

        ```swift
        enum FenceState {
            case prose
            case code

            mutating func toggle() {
                self = self == .prose ? .code : .prose
            }
        }

        func scanFences(in text: String) -> Int {
            var count = 0
            var searchStart = text.startIndex
            while let range = text.range(of: "```", range: searchStart..<text.endIndex) {
                count += 1
                searchStart = range.upperBound
            }
            return count
        }
        ```

        In addition to markdown parsing, `TranscriptView` currently observes `ScrollSignal` directly. Every 60Hz tick triggers a full `TranscriptView.body` evaluation, re-running `TranscriptItem.group(model.entries)` and diffing a non-lazy `VStack` over the full conversation history.

        Here is a third block demonstrating a **configuration** snippet with nested formatting and multiple lines:

        ```json
        {
          "streaming": {
            "fps": 60,
            "framesToDrainBacklog": 8,
            "lazyStack": true,
            "isolatedScrollFollower": true
          },
          "timers": {
            "taskRowIntervalSeconds": 0.1,
            "stopWhenFinished": true
          }
        }
        ```

        Once a `TaskRow` finishes, `entry.finishedAt` is non-nil, yet its `TimelineView(.periodic(from: .now, by: 0.1))` keeps firing 10 times per second forever for every completed computer-use task in the transcript.

        Replacing that with a static `Text` label once `finishedAt != nil` removes all idle 10Hz wakeups while keeping the live elapsed timer active during execution.

        Finally, let's verify a fourth code block and closing summary so the payload is roughly 4KB of realistic mixed markdown and fenced code:

        ```bash
        ./scripts/test.sh
        ./scripts/format.sh --check
        ```

        With **segment-level** and **paragraph-level** caching, completed sections are parsed once and reused across all subsequent frames. Only the active trailing slice is updated on each 60Hz frame, and `flush()` ensures the final output matches a full `MessageSegment.split` + `AttributedString(markdown:)` pass identically.

        Let's also look at an extra prose section with **bold**, *italic*, `monospaced tokens`, and a [reference link](https://developer.apple.com/documentation/swiftui) so the streaming workload exercises realistic markdown syntax density across multiple paragraphs.

        ```swift
        struct IncrementalBenchmarkSummary {
            let replyBytes: Int
            let frameCount: Int
            let baselineMilliseconds: Double
            let cachedMilliseconds: Double

            var speedup: Double {
                cachedMilliseconds > 0 ? baselineMilliseconds / cachedMilliseconds : 0
            }
        }
        ```

        Finally, separating scroll-signal observation into a dedicated `ScrollFollower` view prevents 60Hz `scroll.tick` increments from invalidating `TranscriptView.body`, avoiding repeated `TranscriptItem.group(model.entries)` calls and eager `VStack` diffs while streaming.

        This keeps `@MainActor` frame times low even for long replies with many code blocks, long transcripts, and multiple completed `use_computer` tasks in history.
        """
    }

    private static func frameChunks(of text: String, frames: Int) -> [String] {
        let chars = Array(text)
        guard !chars.isEmpty, frames > 0 else { return [] }
        var chunks: [String] = []
        var previousEnd = 0
        for frame in 1...frames {
            let end = min(chars.count, (chars.count * frame) / frames)
            chunks.append(String(chars[previousEnd..<end]))
            previousEnd = end
        }
        return chunks
    }

    @Test @MainActor func transcriptItemGroupsTextConsecutiveToolsAndComputerTasks() {
        let userText = TextEntry(role: .user, text: "Hello")
        let readScreen = ToolCallEntry(toolUseID: "t1", name: "read_screen")
        let webSearch = ToolCallEntry(toolUseID: "t2", name: "web_search")
        let computerTask = ToolCallEntry(toolUseID: "t3", name: "use_computer")
        let screenshot = ToolCallEntry(toolUseID: "t4", name: "take_screenshot")
        let assistantText = TextEntry(role: .assistant, text: "Done")

        let entries: [TranscriptEntry] = [
            .text(userText),
            .tool(readScreen),
            .tool(webSearch),
            .tool(computerTask),
            .tool(screenshot),
            .text(assistantText),
        ]

        let items = TranscriptItem.group(entries)
        #expect(items.count == 5)

        if case .text(let first) = items[0] {
            #expect(first.id == userText.id)
        } else {
            Issue.record("Expected .text at index 0")
        }

        if case .tools(let grouped) = items[1] {
            #expect(grouped.map(\.id) == [readScreen.id, webSearch.id])
            #expect(items[1].id == readScreen.id)
        } else {
            Issue.record("Expected .tools at index 1")
        }

        if case .task(let task) = items[2] {
            #expect(task.id == computerTask.id)
        } else {
            Issue.record("Expected .task at index 2")
        }

        if case .tools(let singleTool) = items[3] {
            #expect(singleTool.map(\.id) == [screenshot.id])
        } else {
            Issue.record("Expected .tools at index 3")
        }

        if case .text(let last) = items[4] {
            #expect(last.id == assistantText.id)
        } else {
            Issue.record("Expected .text at index 4")
        }
    }

    @Test func markdownCacheMatchesFullRenderAcrossStreamedChunks() {
        let reply = Self.makeSampleReply()
        let chunks = Self.frameChunks(of: reply, frames: 60)

        var cache = MarkdownCache()
        var accumulated = ""
        for chunk in chunks {
            cache.append(chunk)
            accumulated += chunk
            #expect(cache.segments == RenderedSegment.render(accumulated))
        }

        cache.finalize()
        #expect(cache.segments == RenderedSegment.render(reply))
    }

    @Test func markdownCacheHandlesSplitFencesUnclosedFencesAndEdgeCases() {
        var splitFenceCache = MarkdownCache()
        let splitChunks = ["Hello **world**\n`", "``swift\nlet x = 1\n`", "``\nAfter *fence*"]
        var built = ""
        for chunk in splitChunks {
            splitFenceCache.append(chunk)
            built += chunk
            #expect(splitFenceCache.segments == RenderedSegment.render(built))
        }
        splitFenceCache.finalize()
        #expect(splitFenceCache.segments == RenderedSegment.render(built))

        var unclosedCache = MarkdownCache()
        unclosedCache.append("Look:\n```\n┌──┐")
        #expect(unclosedCache.segments == RenderedSegment.render("Look:\n```\n┌──┐"))

        var fourBackticks = MarkdownCache()
        for ch in "a````b" {
            fourBackticks.append(String(ch))
        }
        fourBackticks.finalize()
        #expect(fourBackticks.segments == RenderedSegment.render("a````b"))

        var emptyCodeBlock = MarkdownCache()
        emptyCodeBlock.append("\n```\n```\n")
        emptyCodeBlock.finalize()
        #expect(emptyCodeBlock.segments == RenderedSegment.render("\n```\n```\n"))
    }

    @Test @MainActor func textEntryFlushMatchesFullMarkdownRender() {
        let reply = Self.makeSampleReply()
        let entry = TextEntry(role: .assistant)
        for chunk in Self.frameChunks(of: reply, frames: 12) {
            entry.enqueue(chunk)
        }
        entry.flush()

        #expect(entry.text == reply)
        #expect(!entry.isStreaming)
        #expect(entry.renderedSegments == RenderedSegment.render(reply))

        let staticAssistant = TextEntry(role: .assistant, text: "Hi **there**\n```\ncode\n```")
        #expect(staticAssistant.renderedSegments == RenderedSegment.render(staticAssistant.text))

        let userEntry = TextEntry(role: .user, text: "plain **user** text")
        #expect(userEntry.renderedSegments.isEmpty)
    }

    @Test @MainActor func taskRowElapsedFormattingAndLiveTimerState() {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        #expect(TaskRow.formatElapsed(from: start, to: start.addingTimeInterval(0)) == "0.0s")
        #expect(TaskRow.formatElapsed(from: start, to: start.addingTimeInterval(3.46)) == "3.5s")
        #expect(TaskRow.formatElapsed(from: start, to: start.addingTimeInterval(-2)) == "0.0s")

        #expect(!TaskRow.needsLiveTimer(startedAt: nil, finishedAt: nil))
        #expect(TaskRow.needsLiveTimer(startedAt: start, finishedAt: nil))
        #expect(!TaskRow.needsLiveTimer(startedAt: start, finishedAt: start.addingTimeInterval(1.2)))

        let entry = ToolCallEntry(toolUseID: "t1", name: "use_computer")
        #expect(!TaskRow.needsLiveTimer(startedAt: entry.startedAt, finishedAt: entry.finishedAt))
        entry.status = .running
        #expect(TaskRow.needsLiveTimer(startedAt: entry.startedAt, finishedAt: entry.finishedAt))
        entry.status = .succeeded
        #expect(!TaskRow.needsLiveTimer(startedAt: entry.startedAt, finishedAt: entry.finishedAt))
    }

    @Test @MainActor func benchmarkStreamingMarkdownAndTranscriptGrouping() {
        let reply = Self.makeSampleReply()
        let chunks = Self.frameChunks(of: reply, frames: 120)
        var prefixes: [String] = []
        prefixes.reserveCapacity(chunks.count)
        var running = ""
        for chunk in chunks {
            running += chunk
            prefixes.append(running)
        }
        #expect(reply.utf8.count >= 3000)

        let clock = ContinuousClock()
        var baselineCount = 0
        let baselineElapsed = clock.measure {
            for prefix in prefixes {
                baselineCount = RenderedSegment.render(prefix).count
            }
        }

        var cachedCount = 0
        var finalCachedSegments: [RenderedSegment] = []
        let cachedElapsed = clock.measure {
            var cache = MarkdownCache()
            for chunk in chunks {
                cache.append(chunk)
                cachedCount = cache.segments.count
            }
            cache.finalize()
            finalCachedSegments = cache.segments
        }

        #expect(baselineCount == cachedCount)
        #expect(finalCachedSegments == RenderedSegment.render(reply))

        var entries: [TranscriptEntry] = []
        for i in 0..<200 {
            switch i % 4 {
            case 0:
                entries.append(.text(TextEntry(role: .user, text: "Prompt \(i)")))
            case 1, 2:
                entries.append(.tool(ToolCallEntry(toolUseID: "tool-\(i)", name: "web_search")))
            default:
                entries.append(.tool(ToolCallEntry(toolUseID: "task-\(i)", name: "use_computer")))
            }
        }

        var groupedCount = 0
        let grouping120Elapsed = clock.measure {
            for _ in 0..<120 {
                groupedCount = TranscriptItem.group(entries).count
            }
        }
        let grouping1Elapsed = clock.measure {
            groupedCount = TranscriptItem.group(entries).count
        }
        #expect(groupedCount == 150)

        let toMs: (Duration) -> Double = { duration in
            Double(duration.components.seconds) * 1000.0 + Double(duration.components.attoseconds) / 1e15
        }
        let baselineMs = toMs(baselineElapsed)
        let cachedMs = toMs(cachedElapsed)
        let speedup = cachedMs > 0 ? baselineMs / cachedMs : 0
        let group120Ms = toMs(grouping120Elapsed)
        let group1Ms = toMs(grouping1Elapsed)

        print(
            String(
                format:
                    "[BENCH AFTER] reply_bytes=%d frames=120 baseline_full_reparse=%.2fms cached_incremental=%.2fms speedup=%.2fx group_200_x120=%.2fms group_200_x1=%.2fms",
                reply.utf8.count, baselineMs, cachedMs, speedup, group120Ms, group1Ms))
        #expect(cachedMs < baselineMs)
    }
}
