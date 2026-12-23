import AVFoundation

/// Speaks Pilot's replies with a voice on this Mac, so a reply starts without a network round trip.
@MainActor
final class PilotSpeaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let enabledKey = "pilotSpeaksReplies"
    private static let echoTail: TimeInterval = 1.5

    @Published private(set) var isSpeaking = false

    private let synthesizer = AVSpeechSynthesizer()
    private var spoken = ""
    private var endedAt: TimeInterval = 0
    private lazy var voice = Self.bestVoice()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// What the microphone may be picking up from the speakers right now.
    var audibleText: String {
        isSpeaking || ProcessInfo.processInfo.systemUptime - endedAt < Self.echoTail ? spoken : ""
    }

    func say(_ text: String) {
        stop()
        guard !text.isEmpty, Self.isEnabled else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = min(AVSpeechUtteranceDefaultSpeechRate * 1.08, AVSpeechUtteranceMaximumSpeechRate)
        spoken = text
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func stop() {
        guard isSpeaking else { return }
        synthesizer.stopSpeaking(at: .immediate)
        ended()
    }

    private func ended() {
        isSpeaking = false
        endedAt = ProcessInfo.processInfo.systemUptime
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let text = utterance.speechString
        Task { @MainActor in
            if self.isSpeaking, self.spoken == text { self.ended() }
        }
    }

    private static func bestVoice() -> AVSpeechSynthesisVoice? {
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == language && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: language)
    }
}
