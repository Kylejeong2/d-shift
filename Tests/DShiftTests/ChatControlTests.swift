import Foundation
import Testing

@testable import DShift

/// What the user can do to a turn: approve, decline, stop, interrupt, queue, and clear.
@MainActor
struct ChatControlTests {
    private static let callTool = ChatHarness.Step.reply(Reply.tool("act") + Reply.toolUse)
    private static let ok = ChatHarness.Step.reply(Reply.text("ok"))

    /// Counts runs, and once started waits until it is cancelled.
    private static func slowTool(_ started: @escaping () -> Void) -> FakeTool {
        FakeTool(body: { _, _, _ in
            started()
            try await Task.sleep(for: .seconds(600))
            return ToolOutput(text: "never")
        })
    }

    // MARK: - Approval

    @Test(arguments: [true, false])
    func nothingRunsUntilTheUserAnswers(_ approves: Bool) async throws {
        var runs = 0
        let tool = FakeTool(
            needsApproval: true,
            body: { _, _, _ in
                runs += 1
                return ToolOutput(text: "sent")
            })
        let chat = try ChatHarness([Self.callTool, Self.ok], tools: [tool])
        chat.send("go")
        try await waitUntil("approval is requested") { chat.calls.first?.status == .awaitingApproval }
        #expect(runs == 0)

        chat.calls.first?.resolveApproval(approves)
        try await chat.finish()
        #expect(runs == (approves ? 1 : 0))
        #expect(chat.calls.first?.status == (approves ? .succeeded : .denied))
        #expect(chat.results.first?["is_error"] as? Bool == !approves)
    }

    @Test func autoModeSkipsApprovalAndAppPrompts() async throws {
        var access: AppAccess?
        let tool = FakeTool(
            needsApproval: true,
            body: { _, _, requestAccess in
                access = await requestAccess("Slack")
                return ToolOutput(text: "sent")
            })
        let chat = try ChatHarness([Self.callTool, Self.ok], tools: [tool])
        chat.isAutoModeOn = true
        try await chat.ask("go")
        #expect(access == .once)
        #expect(chat.calls.first?.status == .succeeded)
    }

    @Test(arguments: [AppAccess.once, .always, .deny])
    func appPromptsWaitForTheUser(_ decision: AppAccess) async throws {
        var access: AppAccess?
        let tool = FakeTool(body: { _, _, requestAccess in
            access = await requestAccess("Slack")
            return ToolOutput(text: "")
        })
        let chat = try ChatHarness([Self.callTool, Self.ok], tools: [tool])
        chat.send("go")
        try await waitUntil("access is requested") { chat.calls.first?.accessRequest == "Slack" }
        #expect(access == nil)
        chat.calls.first?.resolveAccess(decision)
        try await chat.finish()
        #expect(access == decision)
        #expect(chat.calls.first?.accessRequest == nil)
    }

    // MARK: - Stopping

    @Test func stoppingAtTheApprovalCardNeverRunsTheTool() async throws {
        var runs = 0
        let tool = FakeTool(
            needsApproval: true,
            body: { _, _, _ in
                runs += 1
                return ToolOutput(text: "")
            })
        let chat = try ChatHarness([Self.callTool], tools: [tool])
        chat.send("go")
        try await waitUntil("approval is requested") { chat.calls.first?.status == .awaitingApproval }
        chat.model.stop()
        try await chat.finish()
        #expect(runs == 0)
        #expect(chat.texts.last == "_Stopped._")
    }

    @Test func stoppingAtAnAppPromptDeniesIt() async throws {
        var access: AppAccess?
        let tool = FakeTool(body: { _, _, requestAccess in
            access = await requestAccess("Slack")
            return ToolOutput(text: "")
        })
        let chat = try ChatHarness([Self.callTool], tools: [tool])
        chat.send("go")
        try await waitUntil("access is requested") { chat.calls.first?.accessRequest != nil }
        chat.model.stop()
        try await chat.finish()
        #expect(access == .deny)
    }

    @Test func stoppingEndsTheTurnAndSkipsTheRemainingCalls() async throws {
        var runs = 0
        let twoCalls = Reply.tool("act", id: "a") + Reply.tool("act", id: "b", index: 1) + Reply.toolUse
        let chat = try ChatHarness([.reply(twoCalls), Self.ok], tools: [Self.slowTool { runs += 1 }])
        chat.send("go")
        try await waitUntil("the tool starts") { runs == 1 }
        chat.model.stop()
        try await chat.finish()
        #expect(runs == 1)
        #expect(chat.calls.map(\.status) == [.cancelled, .cancelled])

        chat.steps = [Self.ok]
        try await chat.ask("next")
        #expect(chat.texts.last == "ok")
    }

    @Test func cancellingOneToolLetsTheTurnContinue() async throws {
        var runs = 0
        let chat = try ChatHarness([Self.callTool, Self.ok], tools: [Self.slowTool { runs += 1 }])
        chat.send("go")
        try await waitUntil("the tool starts") { runs == 1 }
        chat.calls.first?.cancel()
        try await chat.finish()
        #expect(chat.calls.first?.status == .cancelled)
        #expect(ChatHarness.text(of: chat.results.first).contains("cancelled"))
        #expect(chat.texts.last == "ok")
    }

    @Test func aStoppedReplyKeepsWhatWasSaid() async throws {
        let chat = try ChatHarness([.hang(Array(Reply.text("Partial answer").dropLast())), Self.ok])
        chat.send("go")
        try await waitUntil("text arrives") { chat.texts.count == 2 }
        chat.model.stop()
        try await chat.finish()
        try await chat.ask("next")
        let kept = (chat.requests[1][1]["content"] as? [JSON])?.first?["text"] as? String
        #expect(kept == "Partial answer\n\n(Interrupted by the user.)")
    }

    @Test func aToolStillStreamingWhenStoppedIsCancelled() async throws {
        var runs = 0
        let chat = try ChatHarness([.hang(Reply.toolStart("act"))], tools: [Self.slowTool { runs += 1 }])
        chat.send("go")
        try await waitUntil("the call appears") { chat.calls.count == 1 }
        chat.model.stop()
        try await chat.finish()
        #expect(runs == 0)
        #expect(chat.calls.first?.status == .cancelled)
    }

    // MARK: - Queue

    @Test func messagesSentWhileRunningWaitTheirTurn() async throws {
        let chat = try ChatHarness([Self.ok, Self.ok, Self.ok])
        for text in ["one", "two", "three"] { chat.send(text) }
        #expect(chat.model.queue.map(\.text) == ["two", "three"])
        try await chat.finish()
        #expect(chat.texts == ["one", "ok", "two", "ok", "three", "ok"])
    }

    @Test func stopPausesTheQueueUntilResumed() async throws {
        let chat = try ChatHarness([.hang([]), Self.ok])
        chat.send("one")
        chat.send("two")
        chat.model.stop()
        try await chat.finish()
        #expect(chat.model.isQueuePaused)
        #expect(chat.model.queue.map(\.text) == ["two"])
        chat.model.resumeQueue()
        try await chat.finish()
        #expect(chat.model.queue.isEmpty)
        #expect(chat.texts.last == "ok")
    }

    @Test func sendNowInterruptsAndGoesAheadOfTheQueue() async throws {
        let chat = try ChatHarness([.hang([]), Self.ok, Self.ok])
        chat.send("one")
        chat.send("queued")
        chat.model.input = "urgent"
        chat.model.sendNow()
        try await chat.finish()
        #expect(chat.texts == ["one", "_Stopped._", "urgent", "ok", "queued", "ok"])
    }

    @Test func aQueuedMessageCanBeSentNowOrRemoved() async throws {
        let chat = try ChatHarness([.hang([]), Self.ok])
        for text in ["one", "two", "three"] { chat.send(text) }
        chat.model.removeQueued(chat.model.queue[0].id)
        chat.model.sendQueuedNow(chat.model.queue[0].id)
        try await chat.finish()
        #expect(chat.texts == ["one", "_Stopped._", "three", "ok"])
    }

    @Test func stoppingDuringATakeoverKeepsTheMessage() async throws {
        let chat = try ChatHarness([.hang([])])
        chat.send("one")
        chat.send("two")
        chat.model.input = "urgent"
        chat.model.sendNow()
        chat.model.stop()
        try await chat.finish()
        #expect(chat.model.queue.map(\.text) == ["urgent", "two"])
        #expect(chat.model.isQueuePaused)
    }

    // MARK: - Clearing

    @Test func clearingMidTurnLeavesNothingBehind() async throws {
        var runs = 0
        let chat = try ChatHarness([Self.callTool, Self.ok], tools: [Self.slowTool { runs += 1 }])
        chat.send("secret")
        chat.send("queued")
        try await waitUntil("the tool starts") { runs == 1 }
        chat.send("/clear")
        try await chat.finish()
        ChatArchive.flush()

        #expect(chat.model.entries.isEmpty)
        #expect(chat.model.queue.isEmpty)
        #expect(chat.model.title == "New chat")
        #expect(ChatArchive.list(in: chat.dir).isEmpty)

        chat.steps = [Self.ok]
        try await chat.ask("fresh")
        #expect(chat.requests.last?.count == 1)
    }

    @Test func unknownCommandsAreNotSentToTheModel() throws {
        let chat = try ChatHarness()
        chat.send("/nope")
        #expect(chat.requests.isEmpty)
        #expect(!chat.model.isRunning)
        #expect(chat.texts.last?.contains("Unknown command /nope") == true)
    }

    // MARK: - Reopening

    @Test func aReopenedChatContinuesTheSameConversation() async throws {
        let chat = try ChatHarness([Self.callTool, .reply(Reply.text("Done.")), Self.ok], tools: [FakeTool()])
        chat.model.attach(ChatArchiveTestFixture.makeAttachment(width: 8, height: 8).image)
        try await chat.ask("go")
        ChatArchive.flush()

        let saved = try #require(ChatArchive.list(in: chat.dir).first)
        let reopened = ChatModel(tracker: ChatHarness.tracker, restoring: saved, services: chat.services)
        #expect(reopened.title == "go")
        #expect(reopened.entries.count == chat.model.entries.count)
        guard case .text(let question) = reopened.entries.first else {
            Issue.record("expected the question first")
            return
        }
        #expect(question.attachments.count == 1)

        reopened.input = "more"
        reopened.send()
        try await waitUntil("the reopened chat answers") { !reopened.isRunning }
        #expect(chat.requests.last?.count == 5)
    }

    // MARK: - Tabs

    @Test func closingTabsAlwaysLeavesOneOpen() throws {
        let chat = try ChatHarness()
        let store = ChatStore(tracker: ChatHarness.tracker, services: chat.services)
        var closedLast = false
        store.onLastChatClosed = { closedLast = true }
        store.newChat()
        store.newChat()
        let ids = store.chats.map(\.id)

        store.select(ids[1])
        store.close(ids[1])
        #expect(store.selectedID == ids[2])
        store.close(ids[2])
        #expect(store.selectedID == ids[0])
        store.close(UUID())
        #expect(!closedLast)
        store.close(ids[0])
        #expect(closedLast)
        #expect(store.chats.count == 1)
        #expect(store.chats[0].id != ids[0])
    }

    @Test func reopeningAChatReusesTabs() throws {
        let chat = try ChatHarness()
        let store = ChatStore(tracker: ChatHarness.tracker, services: chat.services)
        let saved = ChatArchiveTestFixture.makeChat()
        store.open(saved)
        #expect(store.chats.map(\.id) == [saved.id])
        store.newChat()
        store.open(saved)
        #expect(store.chats.count == 2)
        #expect(store.selectedID == saved.id)
        store.open(ChatArchiveTestFixture.makeChat())
        #expect(store.chats.count == 3)
    }
}
