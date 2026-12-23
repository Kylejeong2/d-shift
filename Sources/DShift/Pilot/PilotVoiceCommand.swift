import Foundation

enum PilotVoiceCommand: Equatable {
    case stop, pause, resume, yes, no
    case instruction

    private static let filler: Set<String> = [
        "please", "now", "it", "that", "this", "just", "okay", "ok", "everything", "pilot", "hey", "no", "right",
    ]
    private static let stopWords: Set<String> = ["stop", "cancel", "abort", "quit"]
    private static let pausePhrases: Set<String> = ["hold on", "hang on", "wait", "pause", "one second", "one moment"]
    private static let resumePhrases: Set<String> = [
        "continue", "resume", "go on", "keep going", "carry on", "go ahead",
    ]
    private static let yesPhrases: Set<String> = ["yes", "approve", "ok", "okay", "go ahead", "send it", "do it"]
    private static let noPhrases: Set<String> = ["no", "don't", "dont", "decline", "no don't", "don't do it"]

    static func parse(_ text: String, isConfirming: Bool = false, isRunning: Bool = false) -> PilotVoiceCommand {
        let words = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .split { !$0.isLetter && $0 != "'" }.map(String.init)
        let phrase = words.joined(separator: " ")
        if isConfirming {
            if noPhrases.contains(phrase) { return .no }
            if yesPhrases.contains(phrase) { return .yes }
        }
        if words.contains(where: stopWords.contains),
            words.allSatisfy({ stopWords.contains($0) || filler.contains($0) })
        {
            return .stop
        }
        if isRunning, words.count <= 4 {
            let command = words.drop(while: filler.contains)
            if command.first == "stop" { return .stop }
            let opening = command.prefix(2).joined(separator: " ")
            if command.first == "wait" || ["hold on", "hang on"].contains(opening) { return .pause }
        }
        let core = words.filter { !filler.contains($0) }.joined(separator: " ")
        if pausePhrases.contains(core) { return .pause }
        if resumePhrases.contains(core) { return .resume }
        return .instruction
    }
}
