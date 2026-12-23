import AppKit
import Combine

@MainActor
final class PilotController {
    private let state = PilotViewState()
    private let environment = PilotMac()
    private let stage = PilotStage()
    private let voice = PilotVoice()
    private let session: PilotSession
    private let panel: PilotPanel
    private var takeover: PilotTakeover?
    private var approvalShownAt: TimeInterval?
    private var subscriptions: Set<AnyCancellable> = []

    init() {
        session = PilotSession(
            environment: environment, model: PilotModels.selected,
            makeTransport: {
                try PilotModels.makeTransport(
                    for: $0, instructions: PilotPrompt.instructions, tools: PilotPrompt.tools)
            },
            fallback: PilotModels.fallback)
        panel = PilotPanel(state: state, marker: PilotHands.eventMarker)
        connect()
    }

    func toggle() {
        if session.isRunning {
            stop()
        } else if panel.isVisible {
            panel.hide()
        } else {
            open()
        }
    }

    func shutDown() {
        session.stop()
        close()
    }

    private func open() {
        state.models = PilotModels.all
        state.modelID = session.model.id
        panel.show()
        panel.focusInput()
        session.warmUp()
        Task { [weak self] in await self?.environment.start() }
    }

    private func close() {
        voice.stop()
        session.stop()
        Task { [environment] in await environment.stop() }
        takeover?.stop()
        takeover = nil
        stage.tearDown()
        state.phase = .idle
        state.message = ""
        state.metrics = nil
    }

    private func stop() {
        session.stop()
        voice.stop()
        if panel.isVisible { session.warmUp() }
    }

    private func submit(_ text: String) {
        state.message = ""
        state.metrics = nil
        if !session.isRunning { stage.clearAnnotations() }
        session.submit(text)
    }

    private func heard(_ text: String) {
        var isConfirming = false
        if case .confirming = session.phase { isConfirming = true }
        switch PilotVoiceCommand.parse(text, isConfirming: isConfirming, isRunning: session.isRunning) {
        case .stop: session.isRunning ? stop() : voice.stop()
        case .no: session.resolveApproval(false)
        case .yes: break
        case .pause where session.isRunning: isConfirming ? session.resolveApproval(false) : session.pause()
        case .resume where session.phase == .paused: session.resume()
        case .pause, .resume, .instruction:
            if session.phase == .paused { return session.submit(text, resumes: false) }
            submit(text)
        }
    }

    private func approve() {
        guard let approvalShownAt,
            ProcessInfo.processInfo.systemUptime - approvalShownAt >= PilotApprovalKey.minimumReadingTime
        else { return panel.makeKey() }
        session.resolveApproval(true)
    }

    private func toggleVoice() {
        guard !voice.isListening else { return voice.stop() }
        Task { [weak self] in
            do {
                try await self?.voice.start()
            } catch is CancellationError {
            } catch {
                self?.showVoiceError(error.localizedDescription)
            }
        }
    }

    private func showVoiceError(_ message: String) {
        guard !session.isRunning else { return Log.info("pilot", "voice stopped during a run") }
        state.phase = .failed(message)
    }

    private func phaseChanged(_ phase: PilotPhase) {
        state.phase = phase
        approvalShownAt = nil
        if case .confirming = phase { approvalShownAt = ProcessInfo.processInfo.systemUptime }
        switch phase {
        case .working, .confirming, .paused:
            guard takeover == nil else { return }
            let takeover = PilotTakeover(marker: PilotHands.eventMarker) { [weak self] in self?.stop() }
            takeover.start { [weak self] in self?.session.pause() }
            self.takeover = takeover
        case .idle, .listening, .finished, .failed:
            takeover?.stop()
            takeover = nil
            stage.hideCursor()
            state.modelID = session.model.id
            if session.metrics.total != nil { state.metrics = session.metrics.summary(for: session.model) }
        }
    }

    private func connect() {
        session.onPhase = { [weak self] in self?.phaseChanged($0) }
        session.onMessage = { [weak self] in self?.state.message = $0 }
        session.onAnnotate = { [weak self] annotation in
            guard let annotation else { return self?.stage.clearAnnotations() ?? () }
            self?.stage.add(annotation)
        }
        environment.willAct = { [weak self] in self?.stage.click(at: $0) }

        state.onSubmit = { [weak self] in self?.submit($0) }
        state.onStop = { [weak self] in self?.stop() }
        state.onApprove = { [weak self] in self?.approve() }
        state.onDecline = { [weak self] in self?.session.resolveApproval(false) }
        state.onResume = { [weak self] in self?.session.resume() }
        state.onToggleVoice = { [weak self] in self?.toggleVoice() }
        state.onSelectModel = { [weak self] id in
            guard let self, let model = PilotModels.all.first(where: { $0.id == id }) else { return }
            PilotModels.select(model)
            state.modelID = id
            session.select(model)
        }
        panel.onHide = { [weak self] in self?.close() }

        voice.onUtterance = { [weak self] in self?.heard($0) }
        voice.onError = { [weak self] in self?.showVoiceError($0) }
        voice.$isListening.sink { [weak self] in self?.state.isListening = $0 }.store(in: &subscriptions)
        voice.$partial.sink { [weak self] in self?.state.transcript = $0 }.store(in: &subscriptions)
        voice.$level.sink { [weak self] in self?.state.level = $0 }.store(in: &subscriptions)
    }
}
