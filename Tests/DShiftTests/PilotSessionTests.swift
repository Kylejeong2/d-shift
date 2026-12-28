import Foundation
import Testing

@testable import DShift

@MainActor
private final class FakeEnvironment: PilotEnvironment {
    var performed: [PilotAction] = []
    var observations = 0
    var live: PilotObservation?
    var onPerform: ((PilotAction) async throws -> Void)?
    var observation = PilotObservation(
        appName: "Notes", bundleID: "com.apple.Notes", windowTitle: "Note", tree: "1 Button \"Bold\"",
        elements: [
            1: PilotElement(id: 1, role: "Button", label: "Bold", frame: CGRect(x: 0, y: 0, width: 20, height: 20)),
            2: PilotElement(id: 2, role: "Button", label: "Delete", frame: CGRect(x: 40, y: 0, width: 20, height: 20)),
        ])

    func observe(includeImage: Bool) async throws -> PilotObservation {
        observations += 1
        return observation
    }
    func inspect(for action: PilotAction) async -> PilotObservation { live ?? observation }
    func perform(_ action: PilotAction) async throws {
        try await onPerform?(action)
        performed.append(action)
    }
    func settle() async {}
}

@MainActor
private final class FakeTransport: PilotTransport {
    let events: AsyncThrowingStream<PilotStreamEvent, Error>
    let supportsSteering = true
    private let continuation: AsyncThrowingStream<PilotStreamEvent, Error>.Continuation
    var sent: [PilotInput] = []
    var steers: [String] = []
    var steerError: Error?
    var connectError: Error?
    var isClosed = false

    init() { (events, continuation) = AsyncThrowingStream.makeStream() }

    func connect() async throws { if let connectError { throw connectError } }
    func send(_ input: PilotInput) async throws { sent.append(input) }
    func steer(_ text: String) async throws {
        if let steerError { throw steerError }
        steers.append(text)
    }
    func close() {
        isClosed = true
        continuation.finish()
    }

    func emit(_ events: PilotStreamEvent...) { events.forEach { continuation.yield($0) } }
    func finishResponse(_ id: String, steered: Bool = false) {
        emit(.responseFinished(id: id, steered: steered, inputTokens: 10, cachedTokens: 0, outputTokens: 5))
    }
    func call(_ id: String, _ arguments: String) {
        emit(
            .responseStarted(id: id), .callStarted(callID: id, name: "act"),
            .callFinished(callID: id, arguments: arguments))
        finishResponse(id)
    }
    var lastResult: String? {
        guard case .toolResults(let results, _) = sent.last else { return nil }
        return results.last?.text
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PilotSessionTests {
    private let environment = FakeEnvironment()
    private let transport = FakeTransport()

    private func makeSession() -> PilotSession {
        PilotSession(environment: environment, model: PilotModels.all[0], makeTransport: { [transport] _ in transport })
    }

    private func wait(until condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(2)) }
    }

    @Test func runsAnActionBeforeTheModelFinishesWriting() async throws {
        let session = makeSession()
        session.submit("make it bold")
        try await wait { transport.sent.count == 1 }
        transport.emit(
            .responseStarted(id: "a"), .callStarted(callID: "a", name: "act"),
            .callArguments(callID: "a", delta: #"{"actions":[{"do":"press","element":1},{"do":"#))
        try await wait { environment.performed == [.press(element: 1)] }
        #expect(transport.sent.count == 1)
        session.stop()
    }

    @Test func returnsResultsThenFinishesWithTheReply() async throws {
        let session = makeSession()
        session.submit("make it bold")
        try await wait { transport.sent.count == 1 }
        transport.call("a", #"{"actions":[{"do":"press","element":1}]}"#)
        try await wait { transport.sent.count == 2 }
        #expect(transport.lastResult?.contains("press: ok") == true)
        transport.emit(.responseStarted(id: "b"), .text("Bold is on."))
        transport.finishResponse("b")
        try await wait { session.phase == .finished("Bold is on.") }
        #expect(environment.performed.count == 1)
        #expect(!transport.isClosed)
    }

    @Test func actsOnTheFirstTaskWhileTheUserIsStillTalking() async throws {
        let session = makeSession()
        session.isTalking = true
        session.hear("Still talking: \"make it bold\"")
        try await wait { transport.sent.count == 1 }
        #expect(session.phase == .listening)
        transport.emit(.responseStarted(id: "a"), .callStarted(callID: "a", name: "act"))
        transport.emit(.callArguments(callID: "a", delta: #"{"actions":[{"do":"press","element":1}"#))
        try await wait { environment.performed == [.press(element: 1)] }
        session.hear("Still talking: \"and then\"")
        transport.emit(.callFinished(callID: "a", arguments: #"{"actions":[{"do":"press","element":1}]}"#))
        transport.finishResponse("a")
        try await wait { transport.sent.count == 2 }
        guard case .toolResults(_, let userText) = transport.sent[1] else { return #expect(Bool(false)) }
        #expect(userText == "Still talking: \"and then\"")
        #expect(transport.steers.isEmpty)
        #expect(environment.performed.count == 1)
        session.stop()
    }

    @Test func waitsForMoreWordsAndKeepsTheRunOpen() async throws {
        var messages: [String] = []
        let session = makeSession()
        session.onMessage = { messages.append($0) }
        session.isTalking = true
        session.hear("one")
        try await wait { transport.sent.count == 1 }
        transport.emit(.responseStarted(id: "a"), .text("-"))
        transport.finishResponse("a")
        try await wait { environment.observations == 2 }
        #expect(session.isRunning && session.phase == .listening && messages.isEmpty)
        session.hear("two")
        try await wait { transport.sent.count == 2 }
        guard case .user(let text, _) = transport.sent[1] else { return #expect(Bool(false)) }
        #expect(text == "two\n\n" + PilotPrompt.unchanged)
        #expect(environment.observations == 2)
        transport.emit(.responseStarted(id: "b"), .text("-"))
        transport.finishResponse("b")
        try await wait { environment.observations == 3 }
        session.isTalking = false
        try await wait { transport.sent.count == 3 }
        transport.emit(.responseStarted(id: "c"), .text("-"))
        transport.finishResponse("c")
        try await wait { session.phase == .idle }
        #expect(!session.isRunning)
    }

    @Test func reconnectingRepeatsEverythingTheUserSaid() async throws {
        let second = FakeTransport()
        var made = 0
        let session = PilotSession(
            environment: environment, model: PilotModels.all[0],
            makeTransport: { [transport] _ in
                made += 1
                return made == 1 ? transport : second
            })
        session.warmUp()
        session.isTalking = true
        session.hear("one")
        try await wait { transport.sent.count == 1 }
        transport.emit(.responseStarted(id: "a"), .text("-"))
        transport.finishResponse("a")
        try await wait { environment.observations == 2 }
        session.hear("two")
        try await wait { transport.sent.count == 2 }
        transport.close()
        try await wait { second.sent.count == 1 }
        guard case .user(let text, _) = second.sent[0] else { return #expect(Bool(false)) }
        #expect(text.hasPrefix("one\ntwo\n\n<observation app="))
        session.stop()
    }

    @Test func stoppingMidSentenceSendsNothingMore() async throws {
        let session = makeSession()
        session.isTalking = true
        session.hear("one")
        try await wait { transport.sent.count == 1 }
        transport.emit(.responseStarted(id: "a"), .text("-"))
        transport.finishResponse("a")
        try await wait { environment.observations == 2 }
        session.stop()
        session.isTalking = false
        try await Task.sleep(for: .milliseconds(30))
        #expect(transport.sent.count == 1 && !session.isRunning)
    }

    @Test func declinedActionNeverRunsAndHaltsTheBatch() async throws {
        let session = makeSession()
        session.submit("clean up")
        try await wait { transport.sent.count == 1 }
        transport.call("a", #"{"actions":[{"do":"press","element":2},{"do":"press","element":1}]}"#)
        try await wait { if case .confirming = session.phase { true } else { false } }
        session.resolveApproval(false)
        try await wait { transport.sent.count == 2 }
        #expect(environment.performed.isEmpty)
        #expect(transport.lastResult?.contains("declined") == true)
        session.stop()
    }

    @Test func reachingForTheApproveButtonIsNotATakeover() async throws {
        let session = makeSession()
        session.submit("clean up")
        try await wait { transport.sent.count == 1 }
        transport.call("a", #"{"actions":[{"do":"press","element":2}]}"#)
        try await wait { if case .confirming = session.phase { true } else { false } }
        session.pause()
        session.resolveApproval(true)
        try await wait { environment.performed == [.press(element: 2)] }
        session.stop()
    }

    @Test func approvalIsVoidWhenTheTargetChangesWhileWaiting() async throws {
        let session = makeSession()
        session.submit("clean up")
        try await wait { transport.sent.count == 1 }
        transport.call("a", #"{"actions":[{"do":"press","element":2}]}"#)
        try await wait { if case .confirming = session.phase { true } else { false } }
        var changed = environment.observation
        changed.elements[2] = PilotElement(id: 2, role: "Button", label: "Send", frame: .zero)
        environment.live = changed
        session.resolveApproval(true)
        try await wait { transport.sent.count == 2 }
        #expect(environment.performed.isEmpty)
        session.stop()
    }

    @Test func takeoverStopsTheBatchUntilResumed() async throws {
        let session = makeSession()
        environment.onPerform = { _ in await session.pause() }
        session.submit("make it bold")
        try await wait { transport.sent.count == 1 }
        transport.call("a", #"{"actions":[{"do":"press","element":1},{"do":"type","text":"x"}]}"#)
        try await wait { session.phase == .paused }
        try await Task.sleep(for: .milliseconds(30))
        #expect(transport.sent.count == 1)
        environment.onPerform = nil
        session.resume()
        try await wait { transport.sent.count == 2 }
        #expect(!environment.performed.contains(.type("x")))
        session.stop()
    }

    @Test func staleElementsAreRejectedAfterTheAppChanges() async throws {
        let session = makeSession()
        var other = environment.observation
        other.bundleID = "com.apple.Safari"
        environment.live = other
        session.submit("make it bold")
        try await wait { transport.sent.count == 1 }
        transport.call("a", #"{"actions":[{"do":"press","element":1}]}"#)
        try await wait { transport.sent.count == 2 }
        #expect(environment.performed.isEmpty)
        session.stop()
    }

    @Test func newInstructionsSteerTheRunningResponse() async throws {
        let session = makeSession()
        session.submit("make it bold")
        try await wait { transport.sent.count == 1 }
        transport.emit(.responseStarted(id: "a"))
        session.submit("and italic")
        try await wait { transport.steers == ["and italic"] }
        transport.finishResponse("a", steered: true)
        transport.emit(.responseStarted(id: "b"), .text("Both are on."))
        transport.finishResponse("b")
        try await wait { session.phase == .finished("Both are on.") }
    }

    @Test func instructionsThatCannotSteerTravelWithTheNextResults() async throws {
        transport.steerError = PilotError.transport("no response is running")
        let session = makeSession()
        session.submit("make it bold")
        try await wait { transport.sent.count == 1 }
        environment.onPerform = { _ in
            await session.submit("and italic")
            try await Task.sleep(for: .milliseconds(20))
        }
        transport.call("a", #"{"actions":[{"do":"press","element":1}]}"#)
        try await wait { transport.sent.count == 2 }
        guard case .toolResults(_, let userText) = transport.sent[1] else {
            Issue.record("expected tool results")
            return
        }
        #expect(userText == "and italic")
        session.stop()
    }

    @Test func stopPreventsQueuedActions() async throws {
        let session = makeSession()
        environment.onPerform = { _ in await session.stop() }
        session.submit("make it bold")
        try await wait { transport.sent.count == 1 }
        transport.call("a", #"{"actions":[{"do":"press","element":1},{"do":"type","text":"x"}]}"#)
        try await wait { session.phase == .finished("Stopped.") }
        try await Task.sleep(for: .milliseconds(30))
        #expect(!environment.performed.contains(.type("x")))
        #expect(transport.isClosed)
    }

    @Test func fallsBackWhenTheFirstModelIsUnavailable() async throws {
        let broken = FakeTransport()
        broken.connectError = PilotError.modelUnavailable("no access")
        let models = PilotModels.all
        let session = PilotSession(
            environment: environment, model: models[0],
            makeTransport: { [transport] in $0 == models[0] ? broken : transport },
            fallback: { $0 == models[0] ? models[1] : nil })
        session.submit("make it bold")
        try await wait { transport.sent.count == 1 }
        #expect(session.model == models[1])
        session.stop()
    }

    @Test func reconnectsToTheSameModelAfterAWarmConnectionDrops() async throws {
        let dropped = FakeTransport()
        var transports = [dropped, transport]
        let models = PilotModels.all
        let session = PilotSession(
            environment: environment, model: models[0], makeTransport: { _ in transports.removeFirst() },
            fallback: { _ in models[1] })
        session.warmUp()
        dropped.close()
        session.submit("make it bold")
        try await wait { transport.sent.count == 1 }
        #expect(session.model == models[0])
        session.stop()
    }

    @Test func networkErrorsDoNotSwitchModels() async throws {
        transport.connectError = PilotError.transport("offline")
        let models = PilotModels.all
        let session = PilotSession(
            environment: environment, model: models[0], makeTransport: { [transport] _ in transport },
            fallback: { _ in models[1] })
        session.submit("make it bold")
        try await wait { session.phase == .failed("offline") }
        #expect(session.model == models[0])
    }

    @Test func keepsAddedInstructionsWhenTheConnectionRetries() async throws {
        let dropped = FakeTransport()
        var transports = [dropped, transport]
        let session = PilotSession(
            environment: environment, model: PilotModels.all[0], makeTransport: { _ in transports.removeFirst() })
        session.warmUp()
        session.submit("make it bold")
        try await wait { dropped.sent.count == 1 }
        dropped.emit(.responseStarted(id: "a"))
        session.submit("and italic")
        try await wait { dropped.steers == ["and italic"] }
        dropped.close()
        try await wait { transport.sent.count == 1 }
        transport.call("b", #"{"actions":[{"do":"press","element":1}]}"#)
        try await wait { transport.sent.count == 2 }
        guard case .toolResults(_, let userText) = transport.sent[1] else {
            Issue.record("expected tool results")
            return
        }
        #expect(userText == "and italic")
        session.stop()
    }

    @Test func givesUpOnASilentConnection() async throws {
        let session = PilotSession(
            environment: environment, model: PilotModels.all[0], makeTransport: { [transport] _ in transport },
            firstEventTimeout: .milliseconds(20))
        session.submit("make it bold")
        try await wait { if case .failed = session.phase { true } else { false } }
        #expect(transport.isClosed)
    }

    @Test func startsAgainWhileAStoppedActionIsStillReturning() async throws {
        let second = FakeTransport()
        var transports = [transport, second]
        let session = PilotSession(
            environment: environment, model: PilotModels.all[0], makeTransport: { _ in transports.removeFirst() })
        var release: CheckedContinuation<Void, Never>?
        environment.onPerform = { _ in await withCheckedContinuation { release = $0 } }
        session.submit("make it bold")
        try await wait { transport.sent.count == 1 }
        transport.call("a", #"{"actions":[{"do":"press","element":1},{"do":"type","text":"x"}]}"#)
        try await wait { release != nil }
        session.stop()
        environment.onPerform = nil
        session.submit("try again")
        release?.resume()
        try await wait { second.sent.count == 1 }
        second.emit(.responseStarted(id: "b"), .text("Done again."))
        second.finishResponse("b")
        try await wait { session.phase == .finished("Done again.") }
        #expect(!environment.performed.contains(.type("x")))
    }

    @Test func speechWhilePausedWaitsForResume() async throws {
        let session = makeSession()
        environment.onPerform = { _ in await session.pause() }
        session.submit("make it bold")
        try await wait { transport.sent.count == 1 }
        transport.call("a", #"{"actions":[{"do":"press","element":1}]}"#)
        try await wait { session.phase == .paused }
        session.submit("make it red instead", resumes: false)
        try await Task.sleep(for: .milliseconds(20))
        #expect(session.phase == .paused)
        environment.onPerform = nil
        session.resume()
        try await wait { transport.sent.count == 2 }
        guard case .toolResults(_, let userText) = transport.sent[1] else {
            Issue.record("expected tool results")
            return
        }
        #expect(userText == "make it red instead")
        session.stop()
    }

    @Test func aRejectedSecondInstructionWaitsForTheSteeredReply() async throws {
        let session = makeSession()
        session.submit("make it bold")
        try await wait { transport.sent.count == 1 }
        transport.emit(.responseStarted(id: "a"))
        session.submit("and italic")
        session.submit("and red")
        try await wait { transport.steers.count == 2 }
        transport.finishResponse("a", steered: true)
        transport.emit(.steerFailed("too late"))
        transport.call("b", #"{"actions":[{"do":"press","element":1}]}"#)
        try await wait { transport.sent.count == 2 }
        guard case .toolResults(_, let userText) = transport.sent[1] else {
            Issue.record("expected tool results")
            return
        }
        #expect(userText?.contains("and red") == true)
        session.stop()
    }

    @Test func benchmarkNeverLeavesItsTestWindow() async throws {
        var front: pid_t = 7
        let confined = ConfinedEnvironment(base: environment, processIdentifier: 7, frontPID: { front })
        _ = try await confined.observe(includeImage: true)
        try await confined.perform(.press(element: 1))
        await #expect(throws: PilotError.self) { try await confined.perform(.openApp("Notes")) }
        front = 8
        await #expect(throws: PilotError.self) { try await confined.observe(includeImage: true) }
        await #expect(throws: PilotError.self) { try await confined.perform(.type("x")) }
        #expect(environment.performed == [.press(element: 1)])
        #expect(environment.observations == 1)
    }
}
