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

    @MainActor
    @Test func benchmarkSaveMainActorBlocking() {
        let dir = ChatArchiveTestFixture.makeTempDir()
        defer { ChatArchiveTestFixture.removeDir(dir) }

        let payload = ChatArchiveTestFixture.makeLargePayload(imageCount: 5)
        let attachmentBytes = payload.attachments.map(\.jpeg.count)
        let clock = ContinuousClock()
        var samples: [Double] = []
        var lastChatID = ChatArchiveTestFixture.makeChat().id

        for run in 0..<5 {
            let chat = ChatArchiveTestFixture.makeChat(
                title: "Bench \(run)",
                updatedAtSeconds: 1_700_000_000 + Double(run),
                entries: [
                    SavedChat.Entry(
                        kind: .user, text: "Analyze these", attachmentIDs: payload.attachments.map(\.id)),
                    SavedChat.Entry(kind: .assistant, text: "Done."),
                ]
            )
            lastChatID = chat.id
            let elapsed = clock.measure {
                ChatArchive.save(chat, apiMessages: payload.apiMessages, attachments: payload.attachments, in: dir)
            }
            samples.append(ChatArchiveTestFixture.durationMilliseconds(elapsed))
        }

        ChatArchive.flush()
        #expect(ChatArchive.apiMessages(for: lastChatID, in: dir).count == 2)

        let avgMs = samples.reduce(0, +) / Double(samples.count)
        print(
            "[BENCH] save_main_actor_blocking_ms avg=\(avgMs) samples=\(samples) attachment_bytes=\(attachmentBytes)")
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

    @MainActor
    @Test func benchmarkList50ChatsMainActorBlocking() async {
        let dir = ChatArchiveTestFixture.makeTempDir()
        defer { ChatArchiveTestFixture.removeDir(dir) }

        for index in 0..<50 {
            let chat = ChatArchiveTestFixture.makeChat(
                title: "History chat \(index)",
                updatedAtSeconds: 1_700_000_000 + Double(index * 10)
            )
            ChatArchive.save(chat, apiMessages: [], attachments: [], in: dir)
        }
        ChatArchive.flush()

        let clock = ContinuousClock()
        var syncSamples: [Double] = []
        for _ in 0..<5 {
            let elapsed = clock.measure {
                let listed = ChatArchive.list(in: dir)
                #expect(listed.count == 50)
            }
            syncSamples.append(ChatArchiveTestFixture.durationMilliseconds(elapsed))
        }

        var asyncSamples: [Double] = []
        for _ in 0..<5 {
            var task: Task<[SavedChat], Never>!
            let elapsed = clock.measure {
                task = Task { await ChatArchive.listAsync(in: dir) }
            }
            asyncSamples.append(ChatArchiveTestFixture.durationMilliseconds(elapsed))
            let listed = await task.value
            #expect(listed.count == 50)
        }

        let syncAvgMs = syncSamples.reduce(0, +) / Double(syncSamples.count)
        let asyncAvgMs = asyncSamples.reduce(0, +) / Double(asyncSamples.count)
        print(
            "[BENCH] list_sync_main_actor_blocking_ms avg=\(syncAvgMs) samples=\(syncSamples)"
                + " | list_async_main_actor_blocking_ms avg=\(asyncAvgMs) samples=\(asyncSamples)")
    }
}
