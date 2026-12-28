import AppKit

/// A chat as saved to disk, enough to reopen it with its transcript and model context intact.
struct SavedChat: Codable, Identifiable {
    struct Entry: Codable {
        enum Kind: String, Codable { case user, assistant, tool }

        var kind: Kind
        var text: String
        var attachmentIDs: [UUID] = []
        var toolName: String?
        var toolInput: String?
        var toolFailed: Bool?
    }

    let id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var app: String?
    var entries: [Entry]

    var preview: String {
        entries.first { $0.kind == .assistant }?.text ?? ""
    }
}

/// Saved chats live in `history/chats/<id>/`: `chat.json` for the transcript, `api.json` for the raw model messages,
/// and one JPEG per attached image. The daily JSONL log in `ChatHistory` stays as a plain-text audit trail.
enum ChatArchive {
    static let dir = Config.directory("chats", in: Storage.historyDir)

    /// Caps the threads used to decode or search chats, so a large history doesn't take over every core.
    static let readers = min(4, ProcessInfo.processInfo.activeProcessorCount)

    private static let ioQueue = DispatchQueue(label: "dshift.chat-archive", qos: .utility)

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func save(_ chat: SavedChat, apiMessages: [JSON], attachments: [Attachment], in directory: URL = dir) {
        let attachmentPayloads = attachments.map { ($0.id, $0.jpeg) }
        let messages = apiMessages
        ioQueue.async {
            let folder = directory.appendingPathComponent(chat.id.uuidString, isDirectory: true)
            let fileManager = FileManager.default
            try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            for (attachmentID, jpeg) in attachmentPayloads {
                let file = folder.appendingPathComponent("\(attachmentID.uuidString).jpg")
                if !fileManager.fileExists(atPath: file.path) { try? jpeg.write(to: file) }
            }
            if let api = try? JSONSerialization.data(withJSONObject: messages) {
                try? api.write(to: folder.appendingPathComponent("api.json"), options: .atomic)
            }
            try? makeEncoder().encode(chat).write(to: folder.appendingPathComponent("chat.json"), options: .atomic)
        }
    }

    static func flush() {
        ioQueue.sync {}
    }

    /// Newest first. Skips folders that fail to decode rather than failing the whole list.
    static func list(in directory: URL = dir) -> [SavedChat] {
        let folders =
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var chats = [SavedChat?](repeating: nil, count: folders.count)
        chats.withUnsafeMutableBufferPointer { buffer in
            let slots = buffer
            DispatchQueue.concurrentPerform(iterations: readers) { reader in
                let decoder = makeDecoder()
                for index in stride(from: reader, to: folders.count, by: readers) {
                    autoreleasepool {
                        let file = folders[index].appendingPathComponent("chat.json")
                        slots[index] = (try? Data(contentsOf: file)).flatMap {
                            try? decoder.decode(SavedChat.self, from: $0)
                        }
                    }
                }
            }
        }
        return chats.compactMap { $0 }.sorted { $0.updatedAt > $1.updatedAt }
    }

    static func listAsync(in directory: URL = dir) async -> [SavedChat] {
        await withCheckedContinuation { continuation in
            ioQueue.async(qos: .userInitiated, flags: .enforceQoS) {
                continuation.resume(returning: list(in: directory))
            }
        }
    }

    static func apiMessages(for id: UUID, in directory: URL = dir) -> [JSON] {
        let file = directory.appendingPathComponent(id.uuidString).appendingPathComponent("api.json")
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [JSON] ?? []
    }

    static func attachment(_ attachmentID: UUID, in chatID: UUID, directory: URL = dir) -> Attachment? {
        let file = directory.appendingPathComponent(chatID.uuidString).appendingPathComponent(
            "\(attachmentID.uuidString).jpg")
        return (try? Data(contentsOf: file)).flatMap { Attachment(jpeg: $0, id: attachmentID) }
    }

    static func delete(_ id: UUID, in directory: URL = dir) {
        ioQueue.async {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(id.uuidString))
        }
    }
}
