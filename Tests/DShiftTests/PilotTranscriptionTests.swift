import Foundation
import Testing

@testable import DShift

struct PilotTranscriptionTests {
    private let frame = [Int16](repeating: 1, count: PilotSpeechGate.frameSamples)

    private func object(_ text: String) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
    }

    private func audio(_ message: String?) throws -> Data {
        let event = try object(try #require(message))
        #expect(event["type"] as? String == "input_audio_buffer.append")
        let encoded = try #require(event["audio"] as? String)
        return try #require(Data(base64Encoded: encoded))
    }

    @Test func requestTargetsTranscriptionWithBearerKey() {
        let request = PilotTranscription.request(apiKey: "test-key")
        #expect(request.url?.absoluteString == "wss://api.openai.com/v1/realtime?intent=transcription")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
    }

    @Test func sessionUpdateMatchesTheContract() throws {
        let expected = """
            {"type":"session.update","session":{"type":"transcription","audio":{"input":{
            "format":{"type":"audio/pcm","rate":24000},
            "transcription":{"model":"gpt-live-transcribe","delay":"minimal"},"turn_detection":null}}}}
            """
        #expect(try object(PilotTranscription.sessionUpdate()) == object(expected))
    }

    @Test func parsesServerEvents() {
        #expect(
            PilotTranscription.parse(#"{"type":"input_audio_buffer.committed","item_id":"a"}"#)
                == .committed(itemID: "a"))
        #expect(
            PilotTranscription.parse(
                #"{"type":"conversation.item.input_audio_transcription.delta","item_id":"a","delta":"Op"}"#)
                == .delta(itemID: "a", text: "Op"))
        #expect(
            PilotTranscription.parse(
                #"{"type":"conversation.item.input_audio_transcription.completed","item_id":"a","transcript":"Open"}"#)
                == .completed(itemID: "a", transcript: "Open"))
        #expect(
            PilotTranscription.parse(
                #"{"type":"conversation.item.input_audio_transcription.failed","item_id":"a","error":{"message":"x"}}"#)
                == .failed(itemID: "a", message: "x"))
        #expect(PilotTranscription.parse(#"{"type":"error","error":{"message":"bad"}}"#) == .error("bad"))
        #expect(PilotTranscription.parse(#"{"type":"session.created"}"#) == nil)
        #expect(PilotTranscription.parse("not json") == nil)
    }

    @Test func finalsAreDeliveredInCommitOrder() {
        var turns = PilotTranscription.Turns()
        #expect(turns.apply(.committed(itemID: "a")).isEmpty)
        #expect(turns.apply(.committed(itemID: "b")).isEmpty)
        #expect(turns.apply(.completed(itemID: "b", transcript: "second")).isEmpty)
        #expect(turns.apply(.completed(itemID: "a", transcript: "first")).map(\.text) == ["first", "second"])
        #expect(turns.open.isEmpty)
    }

    @Test func completionWaitsForItsCommit() {
        var turns = PilotTranscription.Turns()
        #expect(turns.apply(.completed(itemID: "b", transcript: "second")).isEmpty)
        #expect(turns.apply(.committed(itemID: "a")).isEmpty)
        #expect(turns.apply(.committed(itemID: "b")).isEmpty)
        #expect(turns.apply(.completed(itemID: "a", transcript: "first")).map(\.text) == ["first", "second"])
    }

    @Test func openSegmentsGrowAndClear() {
        var turns = PilotTranscription.Turns()
        _ = turns.apply(.delta(itemID: "a", text: "Open "))
        _ = turns.apply(.delta(itemID: "a", text: "Mail"))
        #expect(turns.open.map(\.text) == ["Open Mail"])
        _ = turns.apply(.committed(itemID: "a"))
        _ = turns.apply(.delta(itemID: "b", text: "then"))
        #expect(turns.open.map(\.text) == ["Open Mail", "then"])
        #expect(turns.apply(.completed(itemID: "a", transcript: "Open Mail.")).map(\.text) == ["Open Mail."])
        #expect(turns.open.map(\.text) == ["then"])
    }

    @Test func failedAndEmptyTurnsDoNotBlockLaterOnes() {
        var turns = PilotTranscription.Turns()
        for id in ["a", "b", "c"] { _ = turns.apply(.committed(itemID: id)) }
        #expect(turns.apply(.completed(itemID: "c", transcript: "third")).isEmpty)
        #expect(turns.apply(.failed(itemID: "a", message: "x")).map(\.text) == [""])
        #expect(turns.apply(.completed(itemID: "b", transcript: " ")).map(\.text) == ["", "third"])
    }

    @Test func outboxMergesAudioThenCommits() throws {
        var outbox = PilotTranscription.Outbox()
        for _ in 0..<10 { outbox.append(frame) }
        outbox.commit()
        outbox.append(frame)
        #expect(try audio(outbox.next()).count == 10 * frame.count * 2)
        #expect(outbox.next() == PilotTranscription.commit)
        #expect(try audio(outbox.next()).count == frame.count * 2)
        #expect(outbox.next() == nil)
    }

    @Test func outboxEncodesLittleEndianSamples() throws {
        var outbox = PilotTranscription.Outbox()
        outbox.append([1, -2])
        #expect(try audio(outbox.next()) == Data([0x01, 0x00, 0xFE, 0xFF]))
    }

    @Test func outboxDropsTheOldestAudioPastTwoSeconds() throws {
        var outbox = PilotTranscription.Outbox()
        for index in 0..<150 { outbox.append([Int16](repeating: Int16(index), count: frame.count)) }
        #expect(outbox.queuedFrames == 100)
        let data = try audio(outbox.next())
        #expect(data.count == 100 * frame.count * 2)
        #expect(data.first == 50)
    }

    @Test func outboxSkipsCommitsWhoseAudioWasDropped() throws {
        var outbox = PilotTranscription.Outbox()
        for _ in 0..<10 { outbox.append(frame) }
        outbox.commit()
        for _ in 0..<100 { outbox.append(frame) }
        outbox.commit()
        #expect(try audio(outbox.next()).count == 100 * frame.count * 2)
        #expect(outbox.next() == PilotTranscription.commit)
        #expect(outbox.next() == nil)
    }
}
