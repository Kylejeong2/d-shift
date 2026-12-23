import SwiftUI

@MainActor
final class PilotViewState: ObservableObject {
    private static let maxHeardLength = 80

    @Published var phase: PilotPhase = .idle
    @Published var heard = ""
    @Published var message = ""
    @Published var isListening = false
    @Published var isStartingVoice = false
    @Published var level: Double = 0
    @Published var modelID = ""
    @Published var models: [PilotModel] = []

    var onStop: () -> Void = {}
    var onClose: () -> Void = {}
    var onToggleVoice: () -> Void = {}
    var onApprove: () -> Void = {}
    var onDecline: () -> Void = {}
    var onResume: () -> Void = {}
    var onSelectModel: (String) -> Void = { _ in }

    var isActive: Bool {
        switch phase {
        case .working, .confirming, .paused: true
        case .idle, .listening, .finished, .failed: false
        }
    }

    var modelTitle: String { models.first { $0.id == modelID }?.title ?? "Model" }

    var status: String {
        switch phase {
        case .confirming: "Waiting for your approval"
        case .paused: "You took over"
        case .working(let step): step.isEmpty ? "Working" : step
        case .finished: "Done"
        case .failed: "Couldn\u{2019}t finish"
        case .idle, .listening:
            isListening ? "Listening" : isStartingVoice ? "Starting the microphone" : "Microphone off"
        }
    }

    var detail: String {
        switch phase {
        case .confirming(let reason): reason
        case .finished(let text): text.isEmpty ? message : text
        case .failed(let text): text
        case .idle, .listening, .working, .paused: message
        }
    }

    var prompt: String {
        guard isListening else { return isStartingVoice ? "" : "Click the microphone to talk" }
        if phase == .paused { return "Say \u{201C}continue\u{201D} or what to do next" }
        return isActive ? "Keep talking to add to this" : "Say what you want done"
    }

    /// Long speech scrolls by: the newest words stay, and the oldest drop off the front.
    static func newestWords(of text: String) -> String {
        guard text.count > maxHeardLength else { return text }
        let tail = text.suffix(maxHeardLength)
        let words = tail.firstIndex(where: \.isWhitespace).map { tail[$0...] } ?? tail
        return "\u{2026}" + words.trimmingCharacters(in: .whitespaces)
    }
}

struct PilotView: View {
    static let width: CGFloat = 460

    @ObservedObject var state: PilotViewState
    var releaseFocus: () -> Void = {}
    var onHeightChange: (CGFloat) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !state.detail.isEmpty {
                Text(state.detail)
                    .scaledFont(14)
                    .foregroundStyle(isFailed ? Color.red : .primary)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(state.detail)
                    .transition(.opacity)
            }
            controls
            statusLine
        }
        .padding(12)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .animation(.glide, value: state.phase)
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { onHeightChange(geometry.size.height) }
                    .onChange(of: geometry.size.height) { _, height in onHeightChange(height) }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var controls: some View {
        if case .confirming = state.phase {
            HStack(spacing: 8) {
                pill("Approve", hint: "Return", isPrimary: true, action: state.onApprove)
                pill("Decline", hint: "Esc", action: state.onDecline)
                Spacer(minLength: 0)
                stopButton
            }
        } else {
            HStack(spacing: 8) {
                voiceButton
                words
                if state.phase == .paused { pill("Continue", isPrimary: true, action: state.onResume) }
                if state.isActive {
                    stopButton
                } else {
                    IconButton(systemName: "xmark", help: "Close Pilot", size: 28, action: state.onClose)
                }
            }
        }
    }

    private var words: some View {
        Text(state.heard.isEmpty ? state.prompt : PilotViewState.newestWords(of: state.heard))
            .scaledFont(14)
            .foregroundStyle(state.heard.isEmpty ? Theme.quietText : .white)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.surfaceFill, in: Theme.surfaceShape)
            .overlay(Theme.surfaceShape.strokeBorder(Theme.stroke))
            .accessibilityLabel(state.heard.isEmpty ? state.prompt : "You said: \(state.heard)")
    }

    private var statusLine: some View {
        HStack(spacing: 6) {
            statusIcon
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
            Text(state.status)
                .lineLimit(1)
                .contentTransition(.opacity)
                .accessibilityLabel("Pilot status: \(state.status)")
            Spacer(minLength: 8)
            modelMenu
        }
        .scaledFont(12)
        .foregroundStyle(Theme.quietText)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch state.phase {
        case .working:
            if reduceMotion {
                Image(systemName: "circle.fill").scaledFont(7).foregroundStyle(Color.accentColor)
            } else {
                LivePixelGrid().scaleEffect(0.75)
            }
        case .confirming: Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        case .paused: Image(systemName: "pause.fill").foregroundStyle(.orange)
        case .finished: Image(systemName: "checkmark").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark").foregroundStyle(.red)
        case .idle, .listening: Image(systemName: state.isListening ? "waveform" : "mic.slash")
        }
    }

    private var modelMenu: some View {
        Menu {
            ForEach(state.models, id: \.id) { model in
                Button {
                    state.onSelectModel(model.id)
                } label: {
                    if model.id == state.modelID {
                        Label(model.title, systemImage: "checkmark")
                    } else {
                        Text(model.title)
                    }
                }
            }
        } label: {
            Text(state.modelTitle)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(state.isActive || state.models.isEmpty)
        .help("Choose the model")
        .accessibilityLabel("Model")
        .accessibilityValue(state.modelTitle)
    }

    private var voiceButton: some View {
        let level = min(max(state.level, 0), 1)
        return Button(action: state.onToggleVoice) {
            Image(systemName: state.isListening ? "mic.fill" : "mic.slash")
        }
        .buttonStyle(RoundButtonStyle(tint: state.isListening ? .red.opacity(0.8) : RoundButtonStyle.quietTint))
        .background {
            if state.isListening {
                Circle()
                    .fill(Color.red.opacity(0.35))
                    .scaleEffect(reduceMotion ? 1 : 1 + level * 0.4)
                    .opacity(reduceMotion ? level : 1)
                    .animation(reduceMotion ? nil : .linear(duration: 0.08), value: level)
            }
        }
        .help(state.isListening ? "Turn the microphone off" : "Turn the microphone on")
        .accessibilityLabel("Microphone")
        .accessibilityValue(state.isListening ? "On" : "Off")
    }

    private var stopButton: some View {
        Button(action: state.onStop) { Image(systemName: "stop.fill") }
            .buttonStyle(RoundButtonStyle())
            .help("Stop Pilot")
            .accessibilityLabel("Stop Pilot")
    }

    private var isFailed: Bool {
        if case .failed = state.phase { return true }
        return false
    }

    private func pill(
        _ title: String, hint: String? = nil, isPrimary: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button {
            releaseFocus()
            action()
        } label: {
            HStack(spacing: 6) {
                Text(title)
                if let hint { Text(hint).scaledFont(11).opacity(0.75) }
            }
        }
        .buttonStyle(ActionButtonStyle(isPrimary: isPrimary))
        .accessibilityLabel(title)
    }
}
