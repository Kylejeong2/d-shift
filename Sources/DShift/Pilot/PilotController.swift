import AppKit
import Combine

@MainActor
final class PilotController {
    private static let quietLimit: Duration = .seconds(180)

    private let state = PilotViewState()
    private let environment = PilotMac()
    private let stage = PilotStage()
    private let voice = PilotVoice()
    private let speaker = PilotSpeaker()
    private let session: PilotSession
    private let panel: PilotPanel
    private var takeover: PilotTakeover?
    private var approvalShownAt: TimeInterval?
    private var listener = PilotListener()
    private var settleCheck: Task<Void, Error>?
    private var quietTimer: Task<Void, Error>?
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
        if state.isActive {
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
        panel.show()
        session.warmUp()
        startVoice()
        Task { [weak self] in await self?.environment.start() }
    }

    var model: PilotModel { session.model }

    func select(_ model: PilotModel) {
        PilotModels.select(model)
        silence()
        session.select(model)
        if !panel.isVisible { session.stop() }
    }

    private func close() {
        stopVoice()
        session.stop()
        speaker.stop()
        Task { [environment] in await environment.stop() }
        takeover?.stop()
        takeover = nil
        stage.tearDown()
        state.phase = .idle
        state.message = ""
    }

    private func stop() {
        silence()
        session.stop()
        speaker.stop()
        if panel.isVisible { session.warmUp() }
    }

    /// Forgets speech in progress, so the rest of a stopped sentence doesn't start a new run.
    private func silence() {
        settleCheck?.cancel()
        listener.dropOpen(at: ProcessInfo.processInfo.systemUptime)
        state.heard = ""
        session.isTalking = false
    }

    private func heard(open: [PilotTranscription.Segment], final: [PilotTranscription.Segment]) {
        let effects = listener.hear(open: open, final: final, at: ProcessInfo.processInfo.systemUptime, in: context)
        apply(effects)
        guard listener.isTalking else { return }
        settleCheck?.cancel()
        settleCheck = Task { [weak self] in
            try await Task.sleep(for: .seconds(PilotSpeechPacer.settleTime))
            guard let self else { return }
            apply(listener.recheck(at: ProcessInfo.processInfo.systemUptime, in: context))
        }
    }

    private var context: PilotListener.Context {
        var context = PilotListener.Context(isRunning: session.isRunning, audibleReply: speaker.audibleText)
        if case .confirming = session.phase { context.isConfirming = true }
        return context
    }

    private func apply(_ effects: [PilotListener.Effect]) {
        for effect in effects {
            switch effect {
            case .bargeIn: speaker.stop()
            case .command(let command): obey(command)
            case .speech(let piece, let isNew): deliver(piece, isNew: isNew)
            }
        }
        if listener.isTalking {
            if !session.isTalking {
                state.message = ""
                session.prepare()
            }
            limitQuiet()
        }
        state.heard = listener.caption
        session.isTalking = listener.isTalking
    }

    private func deliver(_ piece: PilotSpeechPacer.Piece, isNew: Bool) {
        guard session.isRunning || !piece.text.isEmpty else { return }
        let text = PilotPrompt.speech(piece.text, isTalking: listener.isTalking, isCorrection: piece.isCorrection)
        if !session.isRunning { stage.clearAnnotations() }
        if isNew, piece.isFinal, context.isConfirming {
            session.submit(text)
        } else {
            session.hear(text)
            if isNew, session.phase == .paused { session.resume() }
        }
    }

    private func obey(_ command: PilotVoiceCommand) {
        switch command {
        case .stop: session.isRunning ? stop() : speaker.stop()
        case .no: session.resolveApproval(false)
        case .pause: context.isConfirming ? session.resolveApproval(false) : session.pause()
        case .resume: session.resume()
        case .yes, .instruction: break
        }
        listener.clearCaption()
    }

    private func approve() {
        guard let approvalShownAt,
            ProcessInfo.processInfo.systemUptime - approvalShownAt >= PilotApprovalKey.minimumReadingTime
        else { return panel.makeKey() }
        session.resolveApproval(true)
    }

    private func toggleVoice() {
        voice.isListening || state.isStartingVoice ? stopVoice() : startVoice()
    }

    private func startVoice() {
        guard !voice.isListening, !state.isStartingVoice else { return }
        state.isStartingVoice = true
        Task { [weak self] in
            do {
                try await self?.voice.start()
                self?.limitQuiet()
            } catch is CancellationError {
                return
            } catch {
                self?.showVoiceError(error.localizedDescription)
            }
            self?.state.isStartingVoice = false
        }
    }

    private func stopVoice() {
        quietTimer?.cancel()
        voice.stop()
        state.isStartingVoice = false
        silence()
    }

    /// An open microphone nobody is using turns itself off.
    private func limitQuiet() {
        quietTimer?.cancel()
        quietTimer = Task { [weak self] in
            try await Task.sleep(for: Self.quietLimit)
            guard let self, voice.isListening else { return }
            session.isRunning ? limitQuiet() : stopVoice()
        }
    }

    private func showVoiceError(_ message: String) {
        guard !session.isRunning else { return Log.info("pilot", "voice stopped during a run") }
        state.phase = .failed(message)
    }

    private func phaseChanged(_ phase: PilotPhase) {
        approvalShownAt = nil
        switch phase {
        case .confirming(let reason):
            approvalShownAt = ProcessInfo.processInfo.systemUptime
            listener.carryOver()
            speaker.say("\(reason)?")
        case .paused:
            listener.carryOver()
        case .finished(let text):
            listener.clearCaption()
            if !listener.isTalking { speaker.say(text) }
        case .failed(let text):
            silence()
            speaker.say(text)
        case .idle:
            listener.clearCaption()
        case .listening, .working:
            break
        }
        state.heard = listener.caption
        state.phase = phase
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

        state.onStop = { [weak self] in self?.stop() }
        state.onClose = { [weak self] in self?.panel.hide() }
        state.onApprove = { [weak self] in self?.approve() }
        state.onDecline = { [weak self] in self?.session.resolveApproval(false) }
        state.onResume = { [weak self] in self?.session.resume() }
        state.onToggleVoice = { [weak self] in self?.toggleVoice() }
        panel.onHide = { [weak self] in self?.close() }

        voice.onSpeech = { [weak self] in self?.heard(open: $0, final: $1) }
        speaker.$isSpeaking.sink { [weak self] in self?.state.isSpeaking = $0 }.store(in: &subscriptions)
        voice.onError = { [weak self] in self?.showVoiceError($0) }
        voice.$isListening.sink { [weak self] in self?.state.isListening = $0 }.store(in: &subscriptions)
        voice.$level.sink { [weak self] in self?.state.level = $0 }.store(in: &subscriptions)
    }
}
