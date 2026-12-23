import SwiftUI

@MainActor
final class PilotViewState: ObservableObject {
    @Published var phase: PilotPhase = .idle
    @Published var heard = ""
    @Published var message = ""
    @Published var isListening = false
    @Published var isStartingVoice = false
    @Published var isSpeaking = false
    @Published var level: Double = 0

    var onStop: () -> Void = {}
    var onClose: () -> Void = {}
    var onToggleVoice: () -> Void = {}
    var onApprove: () -> Void = {}
    var onDecline: () -> Void = {}
    var onResume: () -> Void = {}

    var isActive: Bool {
        switch phase {
        case .working, .confirming, .paused: true
        case .idle, .listening, .finished, .failed: false
        }
    }

    private static let maxHeardLength = 64

    enum Speaker { case user, pilot }

    struct Line: Equatable {
        let text: String
        let speaker: Speaker
    }

    /// The one thing to read: a decision, then the user's words, then Pilot's reply.
    var headline: Line {
        switch phase {
        case .confirming(let reason): return Line(text: "\(reason)?", speaker: .pilot)
        case .paused where heard.isEmpty: return Line(text: "You took over", speaker: .pilot)
        case .failed(let text) where heard.isEmpty: return Line(text: text, speaker: .pilot)
        case .finished(let text) where heard.isEmpty: return Line(text: text.isEmpty ? "Done." : text, speaker: .pilot)
        default: break
        }
        if !heard.isEmpty { return Line(text: Self.newestWords(of: heard), speaker: .user) }
        if !message.isEmpty { return Line(text: message, speaker: .pilot) }
        if isListening { return Line(text: "Listening", speaker: .pilot) }
        return Line(text: isStartingVoice ? "Starting the microphone" : "Microphone off", speaker: .pilot)
    }

    /// Long speech scrolls by: the newest words stay, and the oldest drop off the front.
    static func newestWords(of text: String) -> String {
        guard text.count > maxHeardLength else { return text }
        let tail = text.suffix(maxHeardLength)
        let words = tail.firstIndex(where: \.isWhitespace).map { tail[$0...] } ?? tail
        return "\u{2026}" + words.trimmingCharacters(in: .whitespaces)
    }

    var caption: String {
        switch phase {
        case .working(let step): return step.isEmpty ? "Working" : step
        case .confirming: return "Press Return to approve, or say \u{201C}no\u{201D}."
        case .paused: return "Say \u{201C}continue\u{201D} or tell Pilot what to do next."
        case .failed: return "Pilot couldn\u{2019}t finish"
        case .idle, .listening, .finished:
            if !isListening { return isStartingVoice ? "" : "Click the microphone to talk" }
            return heard.isEmpty && message.isEmpty && phase == .idle ? "Say what you want done" : ""
        }
    }
}

struct PilotView: View {
    static let width: CGFloat = 480

    @ObservedObject var state: PilotViewState
    var releaseFocus: () -> Void = {}
    var onHeightChange: (CGFloat) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                voiceButton
                words
                Spacer(minLength: 0)
                if state.isActive {
                    IconButton(systemName: "stop.fill", help: "Stop Pilot", size: 32, action: state.onStop)
                } else {
                    IconButton(systemName: "xmark", help: "Close Pilot", size: 32, action: state.onClose)
                }
            }
            choices
        }
        .padding(16)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .fadeUp, value: state.phase)
        .animation(.glide, value: state.headline.speaker)
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { onHeightChange(geometry.size.height) }
                    .onChange(of: geometry.size.height) { _, height in onHeightChange(height) }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var words: some View {
        let line = state.headline
        return VStack(alignment: .leading, spacing: 4) {
            Text(line.text)
                .scaledFont(18, weight: .medium)
                .foregroundStyle(line.speaker == .user ? Theme.quietText : .white)
                .lineLimit(line.speaker == .user ? 2 : 5)
                .fixedSize(horizontal: false, vertical: true)
                .help(line.text)
                .id(line.speaker == .user ? "user" : line.text)
                .swapsInPlace()
                .accessibilityLabel(line.speaker == .user ? "You said: \(line.text)" : line.text)
            if !state.caption.isEmpty {
                HStack(spacing: 8) {
                    captionIcon.accessibilityHidden(true)
                    Text(state.caption)
                        .scaledFont(14)
                        .foregroundStyle(Theme.quietText)
                        .lineLimit(2)
                }
                .id(state.caption)
                .swapsInPlace()
            }
        }
    }

    @ViewBuilder
    private var captionIcon: some View {
        switch state.phase {
        case .working:
            if reduceMotion { Image(systemName: "circle.fill").scaledFont(7) } else { LivePixelGrid() }
        case .confirming: Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        case .paused: Image(systemName: "pause.fill").foregroundStyle(.orange)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .idle, .listening, .finished: EmptyView()
        }
    }

    @ViewBuilder
    private var choices: some View {
        if case .confirming = state.phase {
            HStack(spacing: 8) {
                choice("Approve", isPrimary: true, action: state.onApprove)
                choice("Decline", action: state.onDecline)
            }
            .padding(.leading, 62)
            .transition(reduceMotion ? .opacity : .fadeUp)
        } else if state.phase == .paused {
            choice("Continue", isPrimary: true, action: state.onResume)
                .padding(.leading, 62)
                .transition(reduceMotion ? .opacity : .fadeUp)
        }
    }

    private func choice(_ title: String, isPrimary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title) {
            releaseFocus()
            action()
        }
        .buttonStyle(ActionButtonStyle(isPrimary: isPrimary))
    }

    private var voiceButton: some View {
        Button(action: state.onToggleVoice) {
            ZStack {
                if state.isListening || state.isSpeaking {
                    VoiceWave(
                        level: state.level, isTalking: state.isSpeaking, color: state.isSpeaking ? .accentColor : .white
                    )
                    .transition(.opacity)
                } else {
                    Image(systemName: state.isStartingVoice ? "mic" : "mic.slash.fill")
                        .scaledFont(18, weight: .medium)
                        .foregroundStyle(Theme.quietText)
                        .transition(.opacity)
                }
            }
            .frame(width: 48, height: 48)
            .background(Theme.surfaceFill, in: Theme.surfaceShape)
            .contentShape(Theme.surfaceShape)
            .animation(.glide, value: state.isListening)
            .animation(.glide, value: state.isSpeaking)
        }
        .buttonStyle(.plain)
        .help(state.isListening ? "Turn the microphone off" : "Turn the microphone on")
        .accessibilityLabel("Microphone")
        .accessibilityValue(state.isListening ? "On" : "Off")
    }
}
