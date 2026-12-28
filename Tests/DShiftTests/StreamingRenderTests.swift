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

    private static let longList = (1...60).map {
        "- **Item \($0)** with `code` and enough words to wrap onto another line"
    }
    .joined(separator: "\n")
    private static let longCode =
        "```swift\n" + (1...120).map { "    let value\($0) = \($0)" }.joined(separator: "\n\n") + "\n```"
    private static let mixedReply = """
        # Heading

        \(Array(repeating: "A **bold** paragraph with a [link](https://example.com) that wraps.", count: 20)
            .joined(separator: "\n\n\n"))

        ## Steps

        \(longList)
          - nested

        \(longCode)

        \(makeSampleReply())
        """

    /// Puts a segment's chunks back together, one newline between them.
    private static func joined(_ segment: StreamedSegment) -> AttributedString {
        var chunks = segment.settled
        if chunks.isEmpty || !segment.live.characters.isEmpty { chunks.append(segment.live) }
        var whole = chunks.removeFirst()
        for chunk in chunks { whole += AttributedString("\n") + chunk }
        return whole
    }

    @Test(arguments: [StreamingRenderTests.longList, StreamingRenderTests.longCode, StreamingRenderTests.mixedReply])
    func streamedChunksStayPutAndRejoinToTheFullReply(
        _ reply: String
    ) {
        var cache = MarkdownCache()
        var accumulated = ""
        var previous: [StreamedSegment] = []
        for chunk in Self.frameChunks(of: reply, frames: 200) {
            cache.append(chunk)
            accumulated += chunk
            let streamed = cache.streamedSegments()
            let full = RenderedSegment.render(accumulated).map(StreamedSegment.init)
            #expect(streamed.map(\.isCode) == full.map(\.isCode))
            #expect(streamed.map(Self.joined) == full.map(\.live))
            for (before, after) in zip(previous, streamed) {
                #expect(after.settled.starts(with: before.settled))
            }
            previous = streamed
        }
        #expect(previous.contains { !$0.settled.isEmpty })
        #expect(previous.allSatisfy { $0.live.characters.count < MarkdownCache.chunkLength * 3 })
    }

    @Test func chunksDoNotSplitAStyleThatSpansALineBreak() {
        let reply =
            String(repeating: "word ", count: 100) + "**bold\nstill bold** " + String(repeating: "word ", count: 90)
            + "\n" + String(repeating: "more ", count: 200)
        var cache = MarkdownCache()
        cache.append(reply)
        let streamed = cache.streamedSegments()
        #expect(streamed.first?.settled.count == 1)
        #expect(streamed.map(Self.joined) == RenderedSegment.render(reply).map { StreamedSegment($0).live })
    }

    @Test(arguments: [0.8, 1.0, 1.1, 1.25, 1.5, 1.75]) @MainActor func chunkedReplyIsAsTallAsTheFinishedOne(
        _ zoom: Double
    ) throws {
        let suite = "StreamingRenderTests-\(zoom)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(zoom, forKey: TextZoom.storageKey)
        func height(_ segments: [StreamedSegment]) -> CGFloat {
            let reply = ReplyBody(segments: segments, showsCaret: false).textSelection(.enabled).frame(width: 400)
            return NSHostingView(rootView: reply.defaultAppStorage(defaults)).fittingSize.height
        }

        for reply in [Self.longList, Self.longCode, Self.mixedReply] {
            var cache = MarkdownCache()
            for chunk in Self.frameChunks(of: reply, frames: 200) {
                cache.append(chunk)
                _ = cache.streamedSegments()
            }
            let full = RenderedSegment.render(reply).map(StreamedSegment.init)
            #expect(height(cache.streamedSegments()) == height(full))
        }
    }

    @Test @MainActor func finishedReplyShowsOneTextPerSegment() {
        let entry = TextEntry(role: .assistant)
        entry.enqueue(Self.mixedReply)
        entry.flush()
        #expect(entry.displayedSegments == RenderedSegment.render(Self.mixedReply).map(StreamedSegment.init))
        #expect(entry.displayedSegments.allSatisfy { $0.settled.isEmpty })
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

    @Test @MainActor func finishedTextSurvivesFlushAndLaterStreaming() {
        let restored = "Hi **there**\n\nSecond *paragraph*\n```\ncode\n```"
        let flushed = TextEntry(role: .assistant, text: restored)
        flushed.flush()
        #expect(flushed.renderedSegments == RenderedSegment.render(restored))

        let continued = TextEntry(role: .assistant, text: restored)
        continued.enqueue("\nand **more**")
        continued.flush()
        #expect(continued.text == restored + "\nand **more**")
        #expect(continued.renderedSegments == RenderedSegment.render(continued.text))

        let user = TextEntry(role: .user, text: "plain **user** text")
        user.flush()
        #expect(user.renderedSegments.isEmpty)
    }

    @Test @MainActor func readingRenderedSegmentsPublishesNothing() {
        let entry = TextEntry(role: .assistant, text: "Hi **there**")
        var changes = 0
        let subscription = entry.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        #expect(entry.renderedSegments == RenderedSegment.render(entry.text))
        #expect(entry.renderedSegments == RenderedSegment.render(entry.text))
        #expect(changes == 0)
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
}
