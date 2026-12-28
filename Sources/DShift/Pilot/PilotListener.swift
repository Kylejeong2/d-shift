import Foundation

/// Turns the live transcript into words for the model and commands for Pilot itself.
struct PilotListener {
    enum Effect: Equatable {
        case command(PilotVoiceCommand)
        /// `isNew` is false for speech that began before the current approval or pause.
        case speech(PilotSpeechPacer.Piece, isNew: Bool)
    }

    struct Context {
        var isRunning = false
        var isConfirming = false
    }

    private(set) var caption = ""
    private(set) var isTalking = false

    private var pacer = PilotSpeechPacer()
    private var open: [PilotTranscription.Segment] = []
    private var carried: Set<String> = []

    mutating func hear(
        open: [PilotTranscription.Segment], final: [PilotTranscription.Segment], at now: TimeInterval,
        in context: Context
    ) -> [Effect] {
        var effects: [Effect] = []
        for segment in final { finish(segment, in: context, into: &effects) }
        self.open = open.filter { !$0.text.isEmpty }
        for segment in self.open { follow(segment, at: now, in: context, into: &effects) }

        let live = self.open.filter { !pacer.isDropped($0.id) }
        isTalking = !live.isEmpty
        if isTalking { caption = live.map(\.text).joined(separator: " ") }
        return effects
    }

    /// Checks again for words that have stopped changing.
    mutating func recheck(at now: TimeInterval, in context: Context) -> [Effect] {
        hear(open: open, final: [], at: now, in: context)
    }

    /// Marks what is being said now as begun before an approval or a pause.
    mutating func carryOver() {
        carried = Set(open.map(\.id))
    }

    mutating func dropOpen(at now: TimeInterval) {
        for segment in open { pacer.drop(segment.id, at: now) }
        isTalking = false
        caption = ""
    }

    mutating func clearCaption() {
        if !isTalking { caption = "" }
    }

    private mutating func follow(
        _ segment: PilotTranscription.Segment, at now: TimeInterval, in context: Context, into effects: inout [Effect]
    ) {
        guard !pacer.isDropped(segment.id) else { return }
        if context.isRunning, !pacer.hasSent(segment.id),
            PilotVoiceCommand.parse(segment.text, isRunning: true) == .stop
        {
            pacer.drop(segment.id, at: now)
            effects.append(.command(.stop))
            return
        }
        let command = PilotVoiceCommand.parse(
            segment.text, isConfirming: context.isConfirming, isRunning: context.isRunning)
        guard pacer.hasSent(segment.id) || command == .instruction else { return }
        if let piece = pacer.hear(segment, at: now) {
            effects.append(.speech(piece, isNew: !carried.contains(segment.id)))
        }
    }

    private mutating func finish(
        _ segment: PilotTranscription.Segment, in context: Context, into effects: inout [Effect]
    ) {
        let hasSent = pacer.hasSent(segment.id)
        let isNew = !carried.contains(segment.id)
        let piece = pacer.finish(segment)
        carried.remove(segment.id)
        guard let piece else { return }
        if !hasSent {
            caption = segment.text
            let command = PilotVoiceCommand.parse(
                segment.text, isConfirming: context.isConfirming, isRunning: context.isRunning)
            guard command == .instruction else { return effects.append(.command(command)) }
        }
        effects.append(.speech(piece, isNew: isNew))
    }
}
