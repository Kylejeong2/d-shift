import SwiftUI

@MainActor
final class PilotViewState: ObservableObject {
    @Published var phase: PilotPhase = .idle
    @Published var input = ""
    @Published var transcript = ""
    @Published var message = ""
    @Published var isListening = false
    @Published var level: Double = 0
    @Published var modelID = ""
    @Published var metrics: String?
    @Published var models: [PilotModel] = []
    @Published private(set) var focusRequest = 0

    var onSubmit: (String) -> Void = { _ in }
    var onStop: () -> Void = {}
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

    var hasDraft: Bool { !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var modelTitle: String { models.first { $0.id == modelID }?.title ?? "Model" }

    var status: String {
        switch phase {
        case .confirming: return "Waiting for your approval"
        case .paused: return "You took over"
        case .working(let step) where transcript.isEmpty: return step.isEmpty ? "Working" : step
        case .finished where transcript.isEmpty && !isListening: return "Done"
        case .failed where transcript.isEmpty && !isListening: return "Couldn't finish"
        case .idle, .listening, .working, .finished, .failed:
            if !transcript.isEmpty { return transcript }
            return isListening || phase == .listening ? "Listening" : "Ready"
        }
    }

    var detail: String {
        switch phase {
        case .confirming(let reason): reason
        case .finished(let text): text.isEmpty ? message : text
        case .failed(let text): text
        case .working, .paused: message
        case .idle, .listening: ""
        }
    }

    func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input = ""
        onSubmit(text)
    }

    func requestFocus() { focusRequest += 1 }
}

struct PilotView: View {
    static let width: CGFloat = 460

    @ObservedObject var state: PilotViewState
    var takeFocus: () -> Void = {}
    var releaseFocus: () -> Void = {}
    var onHeightChange: (CGFloat) -> Void = { _ in }

    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !state.detail.isEmpty {
                Text(state.detail)
                    .scaledFont(13)
                    .foregroundStyle(isFailed ? Color.red : .primary)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(state.detail)
            }
            controls
            statusLine
        }
        .padding(12)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { onHeightChange(geometry.size.height) }
                    .onChange(of: geometry.size.height) { _, height in onHeightChange(height) }
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .onChange(of: state.focusRequest) {
            isFocused = false
            DispatchQueue.main.async { isFocused = true }
        }
    }

    @ViewBuilder
    private var controls: some View {
        if case .confirming = state.phase {
            HStack(spacing: 8) {
                pill("Approve", hint: "Return", tint: .accentColor, action: state.onApprove)
                pill("Decline", hint: "Esc", tint: .white.opacity(0.14), action: state.onDecline)
                Spacer(minLength: 0)
                stopButton
            }
        } else {
            HStack(spacing: 8) {
                voiceButton
                field
                if state.phase == .paused {
                    pill("Continue", tint: .accentColor, action: state.onResume)
                }
                if state.hasDraft || !state.isActive {
                    round(
                        "arrow.up", label: "Send", tint: state.hasDraft ? .accentColor : .white.opacity(0.12),
                        action: submit
                    )
                    .disabled(!state.hasDraft)
                }
                if state.isActive { stopButton }
            }
        }
    }

    private var field: some View {
        TextField(state.isActive ? "Add an instruction..." : "What should Pilot do?", text: $state.input)
            .textFieldStyle(.plain)
            .scaledFont(13)
            .focused($isFocused)
            .onSubmit(submit)
            .simultaneousGesture(TapGesture().onEnded(takeFocus))
            .accessibilityLabel("Instruction for Pilot")
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.surfaceFill, in: Theme.surfaceShape)
            .overlay(Theme.surfaceShape.strokeBorder(Theme.stroke))
    }

    private var statusLine: some View {
        HStack(spacing: 6) {
            statusIcon
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
            Text(state.status)
                .lineLimit(1)
                .truncationMode(state.transcript.isEmpty ? .tail : .head)
                .accessibilityLabel("Pilot status: \(state.status)")
            Spacer(minLength: 8)
            if let metrics = state.metrics {
                Text(metrics)
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("Run metrics: \(metrics)")
            }
            modelMenu
        }
        .scaledFont(11)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch state.phase {
        case .working:
            if reduceMotion {
                Image(systemName: "circle.fill").scaledFont(7).foregroundStyle(Color.accentColor)
            } else {
                TimelineView(.animation) { PixelGrid(time: $0.date.timeIntervalSinceReferenceDate) }
                    .scaleEffect(0.75)
            }
        case .confirming: Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        case .paused: Image(systemName: "pause.fill").foregroundStyle(.orange)
        case .finished: Image(systemName: "checkmark").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark").foregroundStyle(.red)
        case .idle, .listening: Image(systemName: state.isListening ? "waveform" : "cursorarrow")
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
        round(
            state.isListening ? "mic.fill" : "mic",
            label: state.isListening ? "Stop listening" : "Speak to Pilot",
            tint: state.isListening ? .red.opacity(0.8) : .white.opacity(0.12), action: state.onToggleVoice
        )
        .background {
            if state.isListening {
                let level = min(max(state.level, 0), 1)
                Circle()
                    .fill(Color.red.opacity(0.35))
                    .scaleEffect(reduceMotion ? 1 : 1 + level * 0.4)
                    .opacity(reduceMotion ? level : 1)
                    .animation(reduceMotion ? nil : .linear(duration: 0.08), value: level)
            }
        }
        .accessibilityValue(state.isListening ? "Listening" : "Off")
    }

    private var stopButton: some View {
        round("stop.fill", label: "Stop Pilot", tint: .white.opacity(0.18), action: state.onStop)
    }

    private var isFailed: Bool {
        if case .failed = state.phase { return true }
        return false
    }

    private func submit() {
        guard state.hasDraft else { return }
        releaseFocus()
        state.submit()
    }

    private func pill(
        _ title: String, hint: String? = nil, tint: Color, action: @escaping () -> Void
    ) -> some View {
        Button {
            releaseFocus()
            action()
        } label: {
            HStack(spacing: 6) {
                Text(title).scaledFont(12, weight: .medium)
                if let hint {
                    Text(hint).scaledFont(10).opacity(0.7)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .background(tint, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func round(
        _ systemName: String, label: String, tint: Color, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .scaledFont(11, weight: .bold)
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(tint, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
