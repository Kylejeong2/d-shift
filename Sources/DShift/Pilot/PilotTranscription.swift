import Foundation

enum PilotTranscription {
    enum Event: Equatable {
        case committed(itemID: String)
        case delta(itemID: String, text: String)
        case completed(itemID: String, transcript: String)
        case failed(itemID: String, message: String)
        case error(String)
    }

    static let endpoint = URL(string: "wss://api.openai.com/v1/realtime?intent=transcription")!
    static let model = "gpt-live-transcribe"
    static let commit = #"{"type":"input_audio_buffer.commit"}"#

    static func request(apiKey: String) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        return request
    }

    static func sessionUpdate() throws -> String {
        let input: JSON = [
            "format": ["type": "audio/pcm", "rate": PilotSpeechGate.sampleRate] as JSON,
            "transcription": ["model": model, "delay": "minimal"],
            "turn_detection": NSNull(),
        ]
        let event: JSON = [
            "type": "session.update",
            "session": ["type": "transcription", "audio": ["input": input]] as JSON,
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)
    }

    static func append(_ pcm: Data) -> String {
        #"{"type":"input_audio_buffer.append","audio":""# + pcm.base64EncodedString() + #""}"#
    }

    static func parse(_ text: String) -> Event? {
        guard let event = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? JSON else { return nil }
        let itemID = event["item_id"] as? String
        let message = (event["error"] as? JSON)?["message"] as? String
        switch event["type"] as? String {
        case "input_audio_buffer.committed":
            return itemID.map { .committed(itemID: $0) }
        case "conversation.item.input_audio_transcription.delta":
            guard let itemID, let delta = event["delta"] as? String else { return nil }
            return .delta(itemID: itemID, text: delta)
        case "conversation.item.input_audio_transcription.completed":
            return itemID.map { .completed(itemID: $0, transcript: event["transcript"] as? String ?? "") }
        case "conversation.item.input_audio_transcription.failed":
            return itemID.map { .failed(itemID: $0, message: message ?? "Transcription failed.") }
        case "error":
            return .error(message ?? "Transcription error.")
        default:
            return nil
        }
    }

    /// One stretch of speech between pauses. Its text can still change until it is final.
    struct Segment: Equatable {
        let id: String
        let text: String
    }

    struct Turns {
        private struct Turn {
            let id: String
            var text = ""
            var isCommitted = false
            var isFinal = false
        }

        private var turns: [Turn] = []

        var open: [Segment] { turns.map(Self.segment) }

        /// Returns the segments that became final, in the order they were spoken. A failed one has no text.
        mutating func apply(_ event: Event) -> [Segment] {
            switch event {
            case .committed(let itemID):
                var turn = turns.remove(at: index(of: itemID))
                turn.isCommitted = true
                turns.insert(turn, at: turns.firstIndex { !$0.isCommitted } ?? turns.endIndex)
            case .delta(let itemID, let text):
                let index = index(of: itemID)
                if !turns[index].isFinal { turns[index].text += text }
            case .completed(let itemID, let transcript):
                finish(itemID, text: transcript)
            case .failed(let itemID, _):
                finish(itemID, text: "")
            case .error:
                break
            }
            return takeReady()
        }

        private mutating func finish(_ itemID: String, text: String) {
            let index = index(of: itemID)
            turns[index].text = text
            turns[index].isFinal = true
        }

        private mutating func index(of itemID: String) -> Int {
            if let index = turns.firstIndex(where: { $0.id == itemID }) { return index }
            turns.append(Turn(id: itemID))
            return turns.count - 1
        }

        private static func segment(_ turn: Turn) -> Segment {
            Segment(id: turn.id, text: turn.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        private mutating func takeReady() -> [Segment] {
            let ready = turns.prefix { $0.isCommitted && $0.isFinal }
            turns.removeFirst(ready.count)
            return ready.map(Self.segment)
        }
    }

    struct Outbox {
        static let maxFrames = 2000 / PilotSpeechGate.frameMilliseconds
        // The server rejects a commit with less than 100 ms of audio.
        private static let minimumCommitFrames = 100 / PilotSpeechGate.frameMilliseconds

        private enum Item {
            case audio(Data)
            case commit
        }

        private var items: [Item] = []
        private var sentFrames = 0
        private(set) var queuedFrames = 0

        mutating func append(_ frame: [Int16]) {
            items.append(.audio(frame.withUnsafeBytes { Data($0) }))
            queuedFrames += 1
            guard queuedFrames > Self.maxFrames else { return }
            let oldest = items.firstIndex {
                if case .audio = $0 { return true }
                return false
            }
            if let oldest {
                items.remove(at: oldest)
                queuedFrames -= 1
            }
        }

        mutating func commit() {
            items.append(.commit)
        }

        mutating func next() -> String? {
            var pcm = Data()
            while let item = items.first {
                switch item {
                case .audio(let data):
                    pcm.append(data)
                    items.removeFirst()
                    queuedFrames -= 1
                    sentFrames += 1
                case .commit:
                    if !pcm.isEmpty { return PilotTranscription.append(pcm) }
                    items.removeFirst()
                    guard sentFrames >= Self.minimumCommitFrames else { continue }
                    sentFrames = 0
                    return PilotTranscription.commit
                }
            }
            return pcm.isEmpty ? nil : PilotTranscription.append(pcm)
        }
    }
}
