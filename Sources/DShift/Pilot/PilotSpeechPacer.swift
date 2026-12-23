import Foundation

/// Decides which spoken words are ready for the model while the user is still talking.
struct PilotSpeechPacer {
    struct Piece: Equatable {
        let text: String
        let isFinal: Bool
        var isCorrection = false
    }

    /// The newest word can still grow, so it waits until the transcript has been still this long.
    static let settleTime: TimeInterval = 0.25
    private static let firstWords = 2
    /// Words that can't end a command. Sending them would spend a turn on "open my" and make "email" wait behind it.
    private static let unfinished: Set<String> = [
        "a", "about", "all", "also", "an", "and", "any", "at", "but", "by", "can", "could", "for", "from", "her", "his",
        "i", "id", "im", "in", "into", "is", "just", "like", "maybe", "my", "need", "now", "of", "okay", "on", "or",
        "our", "please", "should", "so", "some", "that", "the", "their", "then", "this", "to", "uh", "um", "want",
        "we", "which", "with", "would", "you", "your",
        "add", "call", "change", "check", "click", "close", "create", "delete", "find", "get", "give", "go", "look",
        "make", "move", "open", "play", "press", "pull", "put", "read", "remove", "reply", "say", "saying", "search",
        "select", "send", "set", "show", "start", "switch", "take", "tell", "turn", "type", "write",
    ]

    private struct Progress {
        var words: [String] = []
        var sent: [String] = []
        var changedAt: TimeInterval
        var isDropped = false
    }

    private var progress: [String: Progress] = [:]

    mutating func hear(_ segment: PilotTranscription.Segment, at now: TimeInterval) -> Piece? {
        let words = Self.split(segment.text)
        var state = progress[segment.id] ?? Progress(changedAt: now)
        if state.words != words {
            state.words = words
            state.changedAt = now
        }
        defer { progress[segment.id] = state }
        guard !state.isDropped else { return nil }

        let isSettled = now - state.changedAt >= Self.settleTime
        var ready = (isSettled ? words : words.dropLast())[...]
        while let last = ready.last, Self.unfinished.contains(Self.key(last)) { ready.removeLast() }
        guard ready.count > state.sent.count, ready.count >= Self.firstWords else { return nil }
        let piece = ready.dropFirst(state.sent.count).joined(separator: " ")
        state.sent = Array(ready)
        return Piece(text: piece, isFinal: false)
    }

    /// The rest of a finished segment. Nil when it was dropped, or when it had no words at all.
    mutating func finish(_ segment: PilotTranscription.Segment) -> Piece? {
        let state = progress.removeValue(forKey: segment.id)
        let words = Self.split(segment.text)
        guard state?.isDropped != true else { return nil }
        let sent = state?.sent ?? []
        guard !sent.isEmpty else { return words.isEmpty ? nil : Piece(text: segment.text, isFinal: true) }
        guard !words.isEmpty else { return Piece(text: "", isFinal: true) }
        let isUnchanged = words.count >= sent.count && zip(words, sent).allSatisfy { Self.key($0) == Self.key($1) }
        guard isUnchanged else { return Piece(text: segment.text, isFinal: true, isCorrection: true) }
        return Piece(text: words.dropFirst(sent.count).joined(separator: " "), isFinal: true)
    }

    func hasSent(_ id: String) -> Bool { progress[id]?.sent.isEmpty == false }

    func isDropped(_ id: String) -> Bool { progress[id]?.isDropped == true }

    /// Ignores the rest of a segment, for speech that turned out to be a command or an echo of Pilot's own voice.
    mutating func drop(_ id: String, at now: TimeInterval) {
        progress[id, default: Progress(changedAt: now)].isDropped = true
    }

    static func split(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    static func key(_ word: String) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Whether the microphone picked up Pilot's own reply: the words heard appear in it in the same order.
    static func isEcho(_ heard: String, of spoken: String) -> Bool {
        let heard = split(heard).map(key).filter { !$0.isEmpty }
        guard !heard.isEmpty else { return false }
        var rest = split(spoken).map(key)[...]
        var matches = 0
        for word in heard {
            guard let index = rest.firstIndex(of: word) else { continue }
            matches += 1
            rest = rest[(index + 1)...]
        }
        return Double(matches) >= Double(heard.count) * 0.75
    }
}
