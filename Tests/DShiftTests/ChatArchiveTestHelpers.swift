import AppKit

@testable import DShift

enum ChatArchiveTestFixture {
    static func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "dshift-archive-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func removeDir(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    static func chatFolderExists(id: UUID, in dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent(id.uuidString).path)
    }

    static func makeChat(
        id: UUID = UUID(),
        title: String = "Test chat",
        updatedAtSeconds: TimeInterval = 1_700_000_000,
        entries: [SavedChat.Entry] = [
            SavedChat.Entry(kind: .user, text: "Hello"),
            SavedChat.Entry(kind: .assistant, text: "Hi there"),
        ]
    ) -> SavedChat {
        SavedChat(
            id: id,
            title: title,
            createdAt: Date(timeIntervalSince1970: updatedAtSeconds - 60),
            updatedAt: Date(timeIntervalSince1970: updatedAtSeconds),
            app: "Xcode",
            entries: entries
        )
    }

    static func makeAttachment(width: Int, height: Int, seed: UInt32 = 42, compression: Double = 0.85) -> Attachment {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        if let data = bitmap.bitmapData {
            var state = seed
            let totalBytes = bitmap.bytesPerRow * height
            for index in stride(from: 0, to: totalBytes, by: 4) {
                state = state &* 1_664_525 &+ 1_013_904_223
                data[index] = UInt8((state >> 24) & 0xFF)
                data[index + 1] = UInt8((state >> 16) & 0xFF)
                data[index + 2] = UInt8((state >> 8) & 0xFF)
                data[index + 3] = 255
            }
        }
        let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: compression])!
        return Attachment(jpeg: jpeg)!
    }

    static func makeLargePayload(imageCount: Int = 5) -> (apiMessages: [JSON], attachments: [Attachment]) {
        var attachments: [Attachment] = []
        var imageBlocks: [JSON] = []
        for index in 0..<imageCount {
            let attachment = makeAttachment(width: 640, height: 480, seed: UInt32(index + 1), compression: 0.9)
            attachments.append(attachment)
            imageBlocks.append([
                "type": "image",
                "source": [
                    "type": "base64",
                    "media_type": "image/jpeg",
                    "data": attachment.jpeg.base64EncodedString(),
                ],
            ])
        }
        let apiMessages: [JSON] = [
            ["role": "user", "content": imageBlocks + [["type": "text", "text": "Compare these screenshots"]]],
            ["role": "assistant", "content": [["type": "text", "text": "Here is the comparison."]]],
        ]
        return (apiMessages, attachments)
    }

    static func durationMilliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }
}
