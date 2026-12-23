import Foundation
import Testing

@testable import DShift

struct PilotListenerTests {
    private typealias Segment = PilotTranscription.Segment
    private typealias Piece = PilotSpeechPacer.Piece

    private func open(_ text: String, id: String = "a") -> [Segment] { [Segment(id: id, text: text)] }

    @Test func sendsTheFirstCommandWhileTheSentenceGoesOn() {
        var listener = PilotListener()
        let context = PilotListener.Context()
        #expect(listener.hear(open: open("I want you to open my"), final: [], at: 0, in: context).isEmpty)
        #expect(listener.recheck(at: 0.3, in: context).isEmpty)
        #expect(listener.hear(open: open("I want you to open my email"), final: [], at: 0.4, in: context).isEmpty)
        #expect(
            listener.hear(open: open("I want you to open my email and"), final: [], at: 0.5, in: context)
                == [.speech(Piece(text: "I want you to open my email", isFinal: false), isNew: true)])
        #expect(
            listener.hear(open: open("I want you to open my email and search for"), final: [], at: 0.9, in: context)
                .isEmpty)
        #expect(listener.isTalking)
        #expect(
            listener.hear(
                open: [], final: open("I want you to open my email and search for invoices."), at: 1.5, in: context)
                == [.speech(Piece(text: "and search for invoices.", isFinal: true), isNew: true)])
        #expect(!listener.isTalking)
    }

    @Test func shortAnswersWaitForTheWholePhrase() {
        var listener = PilotListener()
        _ = listener.hear(open: open("Go ahead"), final: [], at: 0, in: .init(isRunning: true))
        #expect(listener.recheck(at: 1, in: .init(isRunning: true)).isEmpty)
        #expect(
            listener.hear(open: [], final: open("Go ahead."), at: 1, in: .init(isRunning: true)) == [.command(.resume)])
    }

    @Test func aPauseReleasesTheLastWord() {
        var listener = PilotListener()
        #expect(listener.hear(open: open("Open my email"), final: [], at: 0, in: .init()).isEmpty)
        #expect(listener.recheck(at: 0.1, in: .init()).isEmpty)
        #expect(
            listener.recheck(at: 0.3, in: .init())
                == [.speech(Piece(text: "Open my email", isFinal: false), isNew: true)])
        #expect(listener.recheck(at: 0.6, in: .init()).isEmpty)
    }

    @Test func reportsWordsTheTranscriptChangedAfterwards() {
        var listener = PilotListener()
        _ = listener.hear(open: open("Open my mail and"), final: [], at: 0, in: .init())
        #expect(
            listener.hear(open: [], final: open("Open my Maps and zoom in"), at: 1, in: .init())
                == [.speech(Piece(text: "Open my Maps and zoom in", isFinal: true, isCorrection: true), isNew: true)])
    }

    @Test func shortCommandsNeverReachTheModel() {
        var listener = PilotListener()
        let running = PilotListener.Context(isRunning: true)
        #expect(listener.hear(open: open("Stop"), final: [], at: 0, in: running) == [.command(.stop)])
        #expect(listener.hear(open: open("Stop the music"), final: [], at: 0.5, in: .init()).isEmpty)
        #expect(listener.hear(open: [], final: open("Stop the music"), at: 1, in: .init()).isEmpty)
        #expect(
            listener.hear(open: [], final: open("No.", id: "b"), at: 2, in: .init(isRunning: true, isConfirming: true))
                == [.command(.no)])
    }

    @Test func ignoresPilotsOwnVoiceButHearsAnInterruption() {
        var listener = PilotListener()
        let speaking = PilotListener.Context(audibleReply: "Your inbox is open, and I found three invoices.")
        #expect(listener.hear(open: open("Your inbox is open"), final: [], at: 0, in: speaking).isEmpty)
        #expect(!listener.isTalking)
        #expect(listener.hear(open: [], final: open("your inbox is open and"), at: 2, in: .init()).isEmpty)
        #expect(
            listener.hear(open: open("archive the first one", id: "b"), final: [], at: 3, in: speaking)
                == [.bargeIn, .speech(Piece(text: "archive the first", isFinal: false), isNew: true)])
    }

    @Test func marksSpeechThatBeganBeforeAnApproval() {
        var listener = PilotListener()
        _ = listener.hear(open: open("Send it and"), final: [], at: 0, in: .init())
        listener.carryOver()
        #expect(
            listener.hear(open: open("Send it and then open Notes and"), final: [], at: 1, in: .init())
                == [.speech(Piece(text: "and then open Notes", isFinal: false), isNew: false)])
    }

    @Test func aFailedTranscriptStillEndsTheSentence() {
        var listener = PilotListener()
        _ = listener.hear(open: open("Open my email and"), final: [], at: 0, in: .init())
        #expect(
            listener.hear(open: [], final: open(""), at: 1, in: .init())
                == [.speech(Piece(text: "", isFinal: true), isNew: true)])
        #expect(!listener.isTalking)
    }

    @Test func droppedSpeechStaysDropped() {
        var listener = PilotListener()
        _ = listener.hear(open: open("Open my email and"), final: [], at: 0, in: .init())
        listener.dropOpen(at: 1)
        #expect(listener.hear(open: open("Open my email and delete it all"), final: [], at: 2, in: .init()).isEmpty)
        #expect(listener.hear(open: [], final: open("Open my email and delete it all"), at: 3, in: .init()).isEmpty)
    }
}
