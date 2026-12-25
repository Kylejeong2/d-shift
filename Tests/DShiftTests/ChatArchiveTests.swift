import Foundation
import Testing

@testable import DShift

struct ChatArchiveTests {
    @Test func roundTripSaveListApiAttachmentAndDelete() throws {
        let dir = ChatArchiveTestFixture.makeTempDir()
        defer { ChatArchiveTestFixture.removeDir(dir) }

        let attachment = ChatArchiveTestFixture.makeAttachment(width: 16, height: 16)
        let older = ChatArchiveTestFixture.makeChat(
            title: "Older chat",
            updatedAtSeconds: 1_700_000_000,
            entries: [
                SavedChat.Entry(kind: .user, text: "First", attachmentIDs: [attachment.id]),
                SavedChat.Entry(kind: .assistant, text: "Reply one"),
            ]
        )
        let newer = ChatArchiveTestFixture.makeChat(
            title: "Newer chat",
            updatedAtSeconds: 1_700_001_000,
            entries: [
                SavedChat.Entry(kind: .user, text: "Second"),
                SavedChat.Entry(kind: .assistant, text: "Reply two"),
            ]
        )
        let messages: [JSON] = [
            ["role": "user", "content": [["type": "text", "text": "First"]]],
            ["role": "assistant", "content": [["type": "text", "text": "Reply one"]]],
        ]

        ChatArchive.save(older, apiMessages: messages, attachments: [attachment], in: dir)
        ChatArchive.save(newer, apiMessages: [], attachments: [], in: dir)
        ChatArchive.flush()

        let listed = ChatArchive.list(in: dir)
        #expect(listed.count == 2)
        #expect(listed.map(\.id) == [newer.id, older.id])

        let restoredMessages = ChatArchive.apiMessages(for: older.id, in: dir)
        #expect(restoredMessages.count == 2)
        #expect(restoredMessages.first?["role"] as? String == "user")

        let restoredAttachment = try #require(ChatArchive.attachment(attachment.id, in: older.id, directory: dir))
        #expect(restoredAttachment.id == attachment.id)
        #expect(restoredAttachment.jpeg == attachment.jpeg)

        ChatArchive.delete(older.id, in: dir)
        ChatArchive.flush()

        #expect(!ChatArchiveTestFixture.chatFolderExists(id: older.id, in: dir))
        #expect(ChatArchive.list(in: dir).map(\.id) == [newer.id])
    }

    @Test func saveFollowedImmediatelyByDeleteLeavesNoFolder() {
        let dir = ChatArchiveTestFixture.makeTempDir()
        defer { ChatArchiveTestFixture.removeDir(dir) }

        let payload = ChatArchiveTestFixture.makeLargePayload(imageCount: 3)
        let chat = ChatArchiveTestFixture.makeChat(title: "Ephemeral")

        ChatArchive.save(chat, apiMessages: payload.apiMessages, attachments: payload.attachments, in: dir)
        ChatArchive.delete(chat.id, in: dir)
        ChatArchive.flush()

        #expect(!ChatArchiveTestFixture.chatFolderExists(id: chat.id, in: dir))
        #expect(ChatArchive.list(in: dir).isEmpty)
    }

    @Test func listAsyncSeesPendingQueuedSaves() async {
        let dir = ChatArchiveTestFixture.makeTempDir()
        defer { ChatArchiveTestFixture.removeDir(dir) }

        let older = ChatArchiveTestFixture.makeChat(title: "Queued older", updatedAtSeconds: 1_700_000_000)
        let newer = ChatArchiveTestFixture.makeChat(title: "Queued newer", updatedAtSeconds: 1_700_000_500)

        ChatArchive.save(older, apiMessages: [], attachments: [], in: dir)
        ChatArchive.save(newer, apiMessages: [], attachments: [], in: dir)

        let listed = await ChatArchive.listAsync(in: dir)
        #expect(listed.map(\.id) == [newer.id, older.id])
    }

    @Test func manyChatsListNewestFirstAroundDamagedOnes() throws {
        let dir = ChatArchiveTestFixture.makeTempDir()
        defer { ChatArchiveTestFixture.removeDir(dir) }
        let chats = (0..<40).map {
            ChatArchiveTestFixture.makeChat(title: "\($0)", updatedAtSeconds: 1_700_000_000 + TimeInterval($0))
        }
        for chat in chats.shuffled() { ChatArchive.save(chat, apiMessages: [], attachments: [], in: dir) }
        ChatArchive.flush()
        let damaged = Set([0, 7, 8, 9, 39].map { chats[$0].id })
        for id in damaged { try TestFS.writeUTF8("{", to: TestFS.child("\(id)/chat.json", in: dir)) }

        let expected = chats.reversed().map(\.id).filter { !damaged.contains($0) }
        #expect(ChatArchive.list(in: dir).map(\.id) == expected)
    }

    @Test func oneDamagedChatDoesNotHideTheRest() throws {
        let dir = ChatArchiveTestFixture.makeTempDir()
        defer { ChatArchiveTestFixture.removeDir(dir) }
        let chat = ChatArchiveTestFixture.makeChat()
        ChatArchive.save(chat, apiMessages: [], attachments: [], in: dir)
        ChatArchive.flush()
        for name in ["broken", "empty"] {
            try TestFS.createDirectory(TestFS.child(name, in: dir))
        }
        try TestFS.writeUTF8("{\"id\":", to: TestFS.child("broken/chat.json", in: dir))
        try TestFS.writeUTF8("[{", to: TestFS.child("\(chat.id)/api.json", in: dir))

        #expect(ChatArchive.list(in: dir).map(\.id) == [chat.id])
        #expect(ChatArchive.apiMessages(for: chat.id, in: dir).isEmpty)
        #expect(ChatArchive.attachment(UUID(), in: chat.id, directory: dir) == nil)
    }

    @Test func savingAgainReplacesTheChat() {
        let dir = ChatArchiveTestFixture.makeTempDir()
        defer { ChatArchiveTestFixture.removeDir(dir) }
        let id = UUID()
        for title in ["Before", "After"] {
            ChatArchive.save(
                ChatArchiveTestFixture.makeChat(id: id, title: title), apiMessages: [], attachments: [], in: dir)
        }
        ChatArchive.flush()
        #expect(ChatArchive.list(in: dir).map(\.title) == ["After"])
    }
}
