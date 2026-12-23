import AVFoundation
import Combine

@MainActor
final class PilotVoice: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var partial = ""
    @Published private(set) var level = 0.0

    var onUtterance: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private var pipeline: PilotVoicePipeline?
    private var attempt = 0

    deinit {
        pipeline?.stop()
    }

    func start() async throws {
        guard !isListening else { return }
        stop()
        let current = attempt
        guard let apiKey = Config.value("OPENAI_API_KEY") else {
            throw PilotError.transport(
                "No OpenAI API key. Set one from the menu bar icon > Set OpenAI API Key, or OPENAI_API_KEY in .env.")
        }
        let isAllowed = await Self.requestMicrophone()
        guard attempt == current else { throw CancellationError() }
        guard isAllowed else { throw PilotError.missingPermission("Microphone") }

        let pipeline = PilotVoicePipeline(request: PilotTranscription.request(apiKey: apiKey))
        self.pipeline = pipeline
        do {
            try await pipeline.start()
        } catch {
            if attempt == current { stop() }
            throw error
        }
        guard attempt == current else { throw CancellationError() }
        isListening = true
        Task { [weak self] in
            for await event in pipeline.events {
                guard let self, self.pipeline === pipeline else { return }
                self.handle(event)
            }
        }
    }

    func stop() {
        attempt += 1
        pipeline?.stop()
        pipeline = nil
        isListening = false
        partial = ""
        level = 0
    }

    private func handle(_ event: PilotVoicePipeline.Event) {
        switch event {
        case .level(let value): level = value
        case .partial(let text): partial = text
        case .utterance(let text): onUtterance?(text)
        case .warning(let message): onError?(message)
        case .failed(let message):
            stop()
            onError?(message)
        }
    }

    private static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }
}

private final class PilotVoicePipeline: @unchecked Sendable {
    enum Event {
        case level(Double)
        case partial(String)
        case utterance(String)
        case warning(String)
        case failed(String)
    }

    private static let levelInterval: TimeInterval = 1.0 / 15
    private static let pingInterval: TimeInterval = 20
    private static let restartDelay: TimeInterval = 0.2
    private static let maxRestartAttempts = 5
    private static let minimumReconnectAge: TimeInterval = 10

    let events: AsyncStream<Event>

    private let continuation: AsyncStream<Event>.Continuation
    private let queue = DispatchQueue(label: "dshift.pilot.voice", qos: .userInitiated)
    private let session = URLSession(configuration: .ephemeral)
    private let request: URLRequest

    private var isStopped = false
    private var engine: AVAudioEngine?
    private var configurationObserver: NSObjectProtocol?
    private var isRestartPending = false
    private var restartAttempts = 0

    private var gate = PilotSpeechGate()
    private var remainder: [Int16] = []
    private var recent: [[Int16]] = []
    private var peakLevel: Float = 0
    private var levelSentAt: TimeInterval = 0

    private var socket: URLSessionWebSocketTask?
    private var connectedAt: TimeInterval?
    private var pingTimer: DispatchSourceTimer?
    private var isSending = false
    private var outbox = PilotTranscription.Outbox()
    private var turns = PilotTranscription.Turns()

    init(request: URLRequest) {
        self.request = request
        (events, continuation) = AsyncStream.makeStream()
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard !isStopped else { return result.resume(throwing: CancellationError()) }
                do {
                    try openSocket()
                    try startEngine()
                    startPinging()
                    Log.info("pilot-voice", "listening")
                    result.resume()
                } catch {
                    tearDown()
                    result.resume(throwing: error)
                }
            }
        }
    }

    func stop() {
        queue.async { [self] in tearDown() }
    }

    private func tearDown() {
        guard !isStopped else { return }
        isStopped = true
        stopEngine()
        pingTimer?.cancel()
        pingTimer = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        session.invalidateAndCancel()
        remainder = []
        recent = []
        outbox = PilotTranscription.Outbox()
        turns = PilotTranscription.Turns()
        continuation.finish()
        Log.info("pilot-voice", "stopped")
    }

    private func fail(_ message: String) {
        guard !isStopped else { return }
        continuation.yield(.failed(message))
        tearDown()
    }

    // MARK: - Microphone

    private func startEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw PilotError.transport("No microphone is available.")
        }
        self.engine = engine
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.scheduleRestart() }
        }
        let converter = PilotAudioConverter()
        let bufferSize = AVAudioFrameCount(format.sampleRate * Double(PilotSpeechGate.frameMilliseconds) / 1000)
        input.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { [weak self] buffer, _ in
            guard let self, let samples = converter.samples(from: buffer) else { return }
            self.queue.async { self.receive(samples) }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stopEngine()
            throw PilotError.transport("The microphone could not start.")
        }
    }

    private func stopEngine() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private func scheduleRestart() {
        guard !isStopped, !isRestartPending else { return }
        guard restartAttempts < Self.maxRestartAttempts else { return fail("The microphone stopped working.") }
        restartAttempts += 1
        isRestartPending = true
        queue.asyncAfter(deadline: .now() + Self.restartDelay) { [weak self] in
            guard let self, !self.isStopped else { return }
            self.isRestartPending = false
            self.stopEngine()
            do {
                try self.startEngine()
                Log.info("pilot-voice", "restarted after an audio device change")
            } catch {
                self.scheduleRestart()
            }
        }
    }

    private func receive(_ samples: [Int16]) {
        guard !isStopped else { return }
        restartAttempts = 0
        remainder += samples
        var start = 0
        while remainder.count - start >= PilotSpeechGate.frameSamples {
            process(Array(remainder[start..<start + PilotSpeechGate.frameSamples]))
            start += PilotSpeechGate.frameSamples
        }
        remainder.removeFirst(start)
        flush()
    }

    private func process(_ frame: [Int16]) {
        let wasSpeaking = gate.isSpeaking
        let event = gate.process(frame)
        publishLevel(gate.level)
        recent.append(frame)
        if recent.count > PilotSpeechGate.maxRecentFrames { recent.removeFirst() }

        if case .started(let recentFrames) = event {
            recent.suffix(recentFrames).forEach { outbox.append($0) }
        } else if wasSpeaking {
            outbox.append(frame)
        }
        if event == .ended { outbox.commit() }
    }

    private func publishLevel(_ rms: Float) {
        peakLevel = max(peakLevel, rms)
        let now = ProcessInfo.processInfo.systemUptime
        guard now - levelSentAt >= Self.levelInterval else { return }
        let decibels = 20 * log10(max(Double(peakLevel), 0.000_01))
        continuation.yield(.level(min(max((decibels + 55) / 45, 0), 1)))
        levelSentAt = now
        peakLevel = 0
    }

    // MARK: - Socket

    private func openSocket() throws {
        let update = try PilotTranscription.sessionUpdate()
        let socket = session.webSocketTask(with: request)
        self.socket = socket
        connectedAt = nil
        socket.resume()
        listen(on: socket)
        transmit(update, on: socket)
    }

    private func startPinging() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.pingInterval, repeating: Self.pingInterval)
        timer.setEventHandler { [weak self] in
            guard let self, self.connectedAt != nil else { return }
            self.socket?.sendPing { _ in }
        }
        pingTimer = timer
        timer.resume()
    }

    private func flush() {
        guard !isSending, let socket, let message = outbox.next() else { return }
        transmit(message, on: socket)
    }

    private func transmit(_ message: String, on socket: URLSessionWebSocketTask) {
        isSending = true
        socket.send(.string(message)) { [weak self] error in
            guard let self else { return }
            self.queue.async {
                guard self.socket === socket, error == nil else { return }
                self.isSending = false
                self.flush()
            }
        }
    }

    private func listen(on socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard !self.isStopped, self.socket === socket else { return }
                switch result {
                case .success(let message):
                    if self.connectedAt == nil { self.connectedAt = ProcessInfo.processInfo.systemUptime }
                    if case .string(let text) = message { self.handle(text) }
                    self.listen(on: socket)
                case .failure:
                    self.socketClosed(socket)
                }
            }
        }
    }

    private func handle(_ text: String) {
        guard let event = PilotTranscription.parse(text) else { return }
        switch event {
        case .error(let message), .failed(_, let message): continuation.yield(.warning(message))
        default: break
        }
        let utterances = turns.apply(event)
        continuation.yield(.partial(turns.partial))
        for utterance in utterances { continuation.yield(.utterance(utterance)) }
    }

    private func socketClosed(_ socket: URLSessionWebSocketTask) {
        let status = (socket.response as? HTTPURLResponse)?.statusCode
        Log.info("pilot-voice", "socket closed, HTTP \(status ?? 0), code \(socket.closeCode.rawValue)")
        if let connectedAt, ProcessInfo.processInfo.systemUptime - connectedAt > Self.minimumReconnectAge {
            outbox = PilotTranscription.Outbox()
            turns = PilotTranscription.Turns()
            continuation.yield(.partial(""))
            do { try openSocket() } catch { fail("Could not reconnect to voice transcription.") }
        } else if status == 401 {
            fail("OpenAI rejected the API key.")
        } else {
            fail("Could not connect to voice transcription.")
        }
    }
}

private final class PilotAudioConverter: @unchecked Sendable {
    private static let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: Double(PilotSpeechGate.sampleRate), channels: 1, interleaved: true)!

    private var converter: AVAudioConverter?
    private var pending: AVAudioPCMBuffer?

    func samples(from buffer: AVAudioPCMBuffer) -> [Int16]? {
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: Self.format)
            if buffer.format.channelCount > 2 {
                converter?.channelMap = [0]
            } else {
                converter?.downmix = true
            }
        }
        let ratio = Self.format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else {
            return nil
        }
        pending = buffer
        defer { pending = nil }
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { [self] _, inputStatus in
            defer { pending = nil }
            inputStatus.pointee = pending == nil ? .noDataNow : .haveData
            return pending
        }
        guard status != .error, let channels = output.int16ChannelData else { return nil }
        return Array(UnsafeBufferPointer(start: channels[0], count: Int(output.frameLength)))
    }
}
