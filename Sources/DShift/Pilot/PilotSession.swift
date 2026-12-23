import AppKit

@MainActor
final class PilotSession {
    private static let maxSteps = 60
    private static let maxDuration: Duration = .seconds(900)

    private struct Call {
        let id: String
        let name: String
        var parser = PilotActionStream()
        var log: [String] = []
        var haltReason: String?
        var isFinished = false
    }

    var onPhase: ((PilotPhase) -> Void)?
    var onMessage: ((String) -> Void)?
    var onAnnotate: ((PilotAnnotation?) -> Void)?

    private(set) var phase: PilotPhase = .idle {
        didSet { if phase != oldValue { onPhase?(phase) } }
    }
    private(set) var metrics = PilotMetrics()
    private(set) var model: PilotModel

    private let environment: PilotEnvironment
    private let makeTransport: (PilotModel) throws -> PilotTransport
    private let fallback: (PilotModel) -> PilotModel?
    private let firstEventTimeout: Duration
    private var transport: PilotTransport?
    private var connection: Task<Void, Error>?
    private var runTask: Task<Void, Never>?
    private var actionTask: Task<Void, Error>?
    private var observation: PilotObservation?
    private var calls: [Call] = []
    private var message = ""
    private var queuedText: [String] = []
    private var pendingSteers: [String] = []
    private var deliveredSteers = 0
    private var isAwaitingContinuation = false
    private var steps = 0
    private var needsImage = true
    private var interruptions = 0
    private var isResponding = false
    private var silenceTimer: Task<Void, Error>?
    private var resumeWaiter: CheckedContinuation<Void, Never>?
    private var approvalWaiter: CheckedContinuation<Bool, Never>?

    init(
        environment: PilotEnvironment, model: PilotModel,
        makeTransport: @escaping (PilotModel) throws -> PilotTransport,
        fallback: @escaping (PilotModel) -> PilotModel? = { _ in nil },
        firstEventTimeout: Duration = .seconds(30)
    ) {
        self.environment = environment
        self.model = model
        self.makeTransport = makeTransport
        self.fallback = fallback
        self.firstEventTimeout = firstEventTimeout
    }

    var isRunning: Bool { runTask != nil }

    func warmUp() {
        guard connection == nil else { return }
        do {
            let transport = try makeTransport(model)
            self.transport = transport
            connection = Task { try await transport.connect() }
        } catch {
            Log.info("pilot", "warm up failed: \(Self.kind(of: error))")
        }
    }

    func select(_ model: PilotModel) {
        stop()
        self.model = model
        warmUp()
    }

    func submit(_ text: String, resumes: Bool = true) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard isRunning else { return start(text) }
        if phase == .paused, !resumes {
            queuedText.append(text)
            return
        }
        interruptions += 1
        if approvalWaiter != nil { resolveApproval(false) }
        queueOrSteer(text)
        if phase == .paused { resume() }
    }

    func pause() {
        guard isRunning, phase != .paused, approvalWaiter == nil else { return }
        interruptions += 1
        actionTask?.cancel()
        phase = .paused
    }

    func resume() {
        guard phase == .paused else { return }
        phase = .working("Continuing")
        resumeWaiter?.resume()
        resumeWaiter = nil
    }

    func stop() {
        let wasRunning = isRunning
        interruptions += 1
        runTask?.cancel()
        runTask = nil
        actionTask?.cancel()
        resolveApproval(false)
        resumeWaiter?.resume()
        resumeWaiter = nil
        disconnect()
        if wasRunning {
            metrics.finish()
            phase = .finished("Stopped.")
        } else {
            phase = .idle
        }
    }

    func resolveApproval(_ approved: Bool) {
        approvalWaiter?.resume(returning: approved)
        approvalWaiter = nil
    }

    private func start(_ text: String) {
        metrics.begin()
        steps = 0
        needsImage = true
        calls = []
        message = ""
        queuedText = []
        pendingSteers = []
        deliveredSteers = 0
        isAwaitingContinuation = false
        phase = .working("Starting")
        runTask = Task { [weak self] in await self?.run(text) }
    }

    private func disconnect() {
        connection?.cancel()
        connection = nil
        transport?.close()
        transport = nil
        silenceTimer?.cancel()
        isResponding = false
    }

    private func run(_ text: String) async {
        let deadline = Task { [weak self] in
            try await Task.sleep(for: Self.maxDuration)
            self?.expire()
        }
        defer { deadline.cancel() }
        do {
            let snapshot = try await environment.observe(includeImage: true)
            try Task.checkCancellation()
            observation = snapshot
            needsImage = false
            try await converse(text + "\n\n" + PilotPrompt.render(snapshot), jpeg: snapshot.jpeg)
        } catch {
            guard !Task.isCancelled else { return }
            Log.info("pilot", "run failed: \(Self.kind(of: error))")
            disconnect()
            finish(.failed(error.localizedDescription))
        }
    }

    private func converse(_ opening: String, jpeg: Data?) async throws {
        var mayReconnect = connection != nil
        while true {
            do {
                try await exchange(opening, jpeg: jpeg)
                return
            } catch {
                try Task.checkCancellation()
                guard metrics.actions == 0 else { throw error }
                if case .modelUnavailable = error as? PilotError, let next = fallback(model) {
                    Log.info("pilot", "\(model.model) unavailable, using \(next.model)")
                    model = next
                } else if mayReconnect {
                    mayReconnect = false
                } else {
                    throw error
                }
                disconnect()
                calls = []
                message = ""
                queuedText = pendingSteers + queuedText
                pendingSteers = []
                deliveredSteers = 0
                isAwaitingContinuation = false
            }
        }
    }

    private func exchange(_ opening: String, jpeg: Data?) async throws {
        if transport == nil {
            let transport = try makeTransport(model)
            self.transport = transport
            connection = Task { try await transport.connect() }
        }
        guard let transport else { return }
        defer { if self.transport === transport { silenceTimer?.cancel() } }
        limitSilence(on: transport)
        try await connection?.value
        try Task.checkCancellation()
        try await transport.send(.user(text: opening, jpeg: jpeg))
        for try await event in transport.events {
            try Task.checkCancellation()
            silenceTimer?.cancel()
            if try await handle(event, on: transport) { return }
            try Task.checkCancellation()
            limitSilence(on: transport)
        }
        try Task.checkCancellation()
        throw PilotError.transport("The connection to the model closed.")
    }

    private func limitSilence(on transport: PilotTransport) {
        silenceTimer?.cancel()
        let limit = isResponding ? firstEventTimeout * 3 : firstEventTimeout
        silenceTimer = Task {
            try await Task.sleep(for: limit)
            Log.info("pilot", "the model went silent")
            transport.close()
        }
    }

    private static func kind(of error: Error) -> String {
        (error as? PilotError)?.kind ?? "\(type(of: error))"
    }

    private func handle(_ event: PilotStreamEvent, on transport: PilotTransport) async throws -> Bool {
        switch event {
        case .activity: break
        case .responseStarted:
            isResponding = true
            isAwaitingContinuation = false
            pendingSteers.removeFirst(min(deliveredSteers, pendingSteers.count))
            deliveredSteers = 0
            calls = []
            message = ""
        case .text(let delta):
            message += delta
            onMessage?(message)
        case .callStarted(let id, let name):
            calls.append(Call(id: id, name: name))
        case .callArguments(let id, let delta):
            guard let index = calls.firstIndex(where: { $0.id == id }) else { break }
            let actions = calls[index].parser.append(delta)
            await run(actions, in: index)
        case .callFinished(let id, let arguments):
            let index: Int
            if let known = calls.firstIndex(where: { $0.id == id }) {
                index = known
            } else {
                calls.append(Call(id: id, name: PilotPrompt.toolName))
                index = calls.count - 1
            }
            let actions = calls[index].parser.finish(arguments)
            await run(actions, in: index)
            try Task.checkCancellation()
            calls[index].isFinished = true
        case .responseFinished(_, let steered, let input, let cached, let output):
            isResponding = false
            deliveredSteers = pendingSteers.count
            metrics.recordStep(input: input, cached: cached, output: output)
            return try await advance(steered: steered, on: transport)
        case .steerFailed:
            queuedText += pendingSteers
            pendingSteers = []
            try await sendQueuedTextIfIdle()
        }
        return false
    }

    private func advance(steered: Bool, on transport: PilotTransport) async throws -> Bool {
        let finished = calls.filter(\.isFinished)
        if finished.isEmpty {
            if steered || !pendingSteers.isEmpty {
                isAwaitingContinuation = !steered
                return false
            }
            if queuedText.isEmpty {
                finish(.finished(message.isEmpty ? "Done." : message))
                return true
            }
        }
        steps += 1
        guard steps < Self.maxSteps else {
            finish(.failed("Stopped after \(Self.maxSteps) steps."))
            return true
        }

        await waitWhilePaused()
        try Task.checkCancellation()
        await environment.settle()
        let snapshot = try await environment.observe(includeImage: needsImage)
        try Task.checkCancellation()
        observation = snapshot
        needsImage = false

        let userText = queuedText.isEmpty ? nil : queuedText.joined(separator: "\n")
        queuedText = []
        let rendered = PilotPrompt.render(snapshot)
        calls = []
        guard let last = finished.indices.last else {
            try await transport.send(.user(text: (userText ?? "") + "\n\n" + rendered, jpeg: snapshot.jpeg))
            return false
        }
        let results = finished.enumerated().map { offset, call in
            let log = (call.log + [call.haltReason].compactMap { $0 }).joined(separator: "\n")
            return PilotToolResult(
                callID: call.id, text: offset == last ? log + "\n\n" + rendered : log,
                jpeg: offset == last ? snapshot.jpeg : nil)
        }
        try await transport.send(.toolResults(results, userText: userText))
        return false
    }

    private func run(_ actions: [Result<PilotAction, PilotError>], in index: Int) async {
        let closedAt = ContinuousClock.now
        for result in actions {
            guard !Task.isCancelled, calls.indices.contains(index), calls[index].haltReason == nil else { return }
            do {
                let action = try result.get()
                try await perform(action, closedAt: closedAt)
                guard !Task.isCancelled else { return }
                calls[index].log.append("\(action.name): ok")
                if case .look = action { needsImage = true }
            } catch {
                guard !Task.isCancelled else { return }
                needsImage = true
                calls[index].haltReason =
                    "Stopped here: \(error.localizedDescription) Later actions in this batch did not run."
                Log.info("pilot", "batch halted")
            }
        }
    }

    private func perform(_ action: PilotAction, closedAt: ContinuousClock.Instant) async throws {
        guard phase != .paused else { throw PilotError.declined("they took over the computer.") }
        switch action {
        case .look: return
        case .annotate(let annotation):
            let space = observation?.space ?? PilotSpace()
            let origin = space.toScreen(annotation.frame.origin)
            let size = CGSize(
                width: annotation.frame.width / space.scale, height: annotation.frame.height / space.scale)
            onAnnotate?(
                PilotAnnotation(
                    shape: annotation.shape, frame: CGRect(origin: origin, size: size), text: annotation.text))
            return
        case .clearAnnotations:
            onAnnotate?(nil)
            return
        default: break
        }

        phase = .working(action.progress(in: observation))
        let interruptionsBefore = interruptions
        let live = await environment.inspect(for: action)
        if action.dependsOnObservation, let observation, live.bundleID != observation.bundleID {
            throw PilotError.invalidAction("the front app changed since the last observation.")
        }
        guard interruptions == interruptionsBefore else {
            throw PilotError.declined("they interrupted before this action.")
        }
        switch PilotPolicy.verdict(for: action, in: live) {
        case .allow: break
        case .block(let reason): throw PilotError.blocked(reason)
        case .confirm(let reason): try await approve(action, reason: reason)
        }
        guard interruptions == interruptionsBefore else {
            throw PilotError.declined("they interrupted before this action.")
        }
        metrics.recordAction(closedAt: closedAt)
        let task = Task { try await environment.perform(action) }
        actionTask = task
        defer { if actionTask == task { actionTask = nil } }
        do {
            try await task.value
        } catch is CancellationError {
            throw PilotError.declined("they interrupted this action, so it may be incomplete.")
        }
    }

    private func approve(_ action: PilotAction, reason: String) async throws {
        phase = .confirming(reason)
        let approved = await withCheckedContinuation { approvalWaiter = $0 }
        guard approved else { throw PilotError.declined("\(reason).") }
        phase = .working(reason)
        let live = await environment.inspect(for: action)
        guard PilotPolicy.verdict(for: action, in: live) == .confirm(reason) else {
            throw PilotError.invalidAction("the screen changed while waiting for approval.")
        }
    }

    private func queueOrSteer(_ text: String) {
        guard let transport, transport.supportsSteering else {
            queuedText.append(text)
            return
        }
        pendingSteers.append(text)
        Task { [weak self] in
            do {
                try await transport.steer(text)
            } catch {
                guard let self, let index = self.pendingSteers.firstIndex(of: text) else { return }
                self.pendingSteers.remove(at: index)
                self.queuedText.append(text)
                try? await self.sendQueuedTextIfIdle()
            }
        }
    }

    private func sendQueuedTextIfIdle() async throws {
        guard isAwaitingContinuation, pendingSteers.isEmpty, !queuedText.isEmpty, let transport else { return }
        isAwaitingContinuation = false
        let text = queuedText.joined(separator: "\n")
        queuedText = []
        try await transport.send(.user(text: text, jpeg: nil))
    }

    private func waitWhilePaused() async {
        guard phase == .paused else { return }
        await withCheckedContinuation { resumeWaiter = $0 }
    }

    private func expire() {
        guard isRunning else { return }
        stop()
        phase = .failed("Stopped after 15 minutes.")
    }

    private func finish(_ phase: PilotPhase) {
        metrics.finish()
        runTask = nil
        Log.info("pilot", "\(model.model) \(metrics.summary(for: model))")
        self.phase = phase
    }
}

extension PilotAction {
    var name: String {
        switch self {
        case .press: "press"
        case .setValue: "set_value"
        case .click: "click"
        case .drag: "drag"
        case .scroll: "scroll"
        case .type: "type"
        case .key: "key"
        case .openApp: "open_app"
        case .openURL: "open_url"
        case .wait: "wait"
        case .look: "look"
        case .annotate: "annotate"
        case .clearAnnotations: "clear_annotations"
        }
    }

    var dependsOnObservation: Bool {
        switch self {
        case .press, .setValue, .click, .drag: true
        case .scroll(let point, _, _): point != nil
        default: false
        }
    }

    func progress(in observation: PilotObservation?) -> String {
        switch self {
        case .press(let id), .setValue(let id, _):
            let label = observation?.elements[id]?.label ?? ""
            return label.isEmpty ? "Working" : "Using \(label.prefix(40))"
        case .click, .drag: return "Clicking"
        case .scroll: return "Scrolling"
        case .type: return "Typing"
        case .key(let keys): return "Pressing \(keys)"
        case .openApp(let app): return "Opening \(app)"
        case .openURL(let url): return "Opening \(url.host ?? "a page")"
        default: return "Working"
        }
    }
}
