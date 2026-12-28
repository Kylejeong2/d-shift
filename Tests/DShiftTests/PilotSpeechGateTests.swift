import Foundation
import Testing

@testable import DShift

struct PilotSpeechGateTests {
    private struct Hit: Equatable {
        let frame: Int
        let event: PilotSpeechGate.Event
    }

    private struct Generator: RandomNumberGenerator {
        var state: UInt64 = 42

        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 32)
        }
    }

    private func silence(_ milliseconds: Int) -> [[Int16]] {
        let frame = [Int16](repeating: 0, count: PilotSpeechGate.frameSamples)
        return Array(repeating: frame, count: milliseconds / PilotSpeechGate.frameMilliseconds)
    }

    private func tone(_ milliseconds: Int, amplitude: Double = 0.2) -> [[Int16]] {
        let frame = (0..<PilotSpeechGate.frameSamples).map { index in
            let phase = 2 * Double.pi * 200 * Double(index) / Double(PilotSpeechGate.sampleRate)
            return Int16(sin(phase) * amplitude * 32767)
        }
        return Array(repeating: frame, count: milliseconds / PilotSpeechGate.frameMilliseconds)
    }

    private func noise(_ milliseconds: Int, amplitude: Int16) -> [[Int16]] {
        var generator = Generator()
        return (0..<milliseconds / PilotSpeechGate.frameMilliseconds).map { _ in
            (0..<PilotSpeechGate.frameSamples).map { _ in Int16.random(in: -amplitude...amplitude, using: &generator) }
        }
    }

    private func run(_ frames: [[Int16]]) -> [Hit] {
        var gate = PilotSpeechGate()
        return frames.enumerated().compactMap { index, frame in
            gate.process(frame).map { Hit(frame: index, event: $0) }
        }
    }

    @Test func silenceNeverStarts() {
        #expect(run(silence(5000)).isEmpty)
    }

    @Test func toneStartsAfterMinimumSpeechAndEndsAfterTrailingSilence() {
        let hits = run(silence(500) + tone(600) + silence(600))
        #expect(
            hits == [
                Hit(frame: 25 + 5, event: .started(recentFrames: 16)),
                Hit(frame: 25 + 30 + 17, event: .ended),
            ])
    }

    @Test func steadyNoiseNeverStarts() {
        #expect(run(noise(5000, amplitude: 1500)).isEmpty)
    }

    @Test func speechIsDetectedAboveNoise() {
        let hits = run(noise(1000, amplitude: 600) + tone(600) + noise(1000, amplitude: 600))
        #expect(hits.map(\.event) == [.started(recentFrames: 16), .ended])
    }

    @Test func noiseThatBeginsLaterIsLearnedAndReleased() {
        let hits = run(silence(500) + noise(6000, amplitude: 3000))
        #expect(hits.map(\.event) == [.started(recentFrames: 16), .ended])
    }

    @Test func shortClickIsIgnored() {
        #expect(run(silence(500) + tone(40, amplitude: 0.9) + silence(1000)).isEmpty)
        #expect(run(silence(500) + tone(100) + silence(1000)).isEmpty)
    }

    @Test func repeatedClicksDoNotAddUp() {
        let click = tone(40, amplitude: 0.9) + silence(200)
        #expect(run(silence(500) + click + click + click + click + click).isEmpty)
    }

    @Test func longSpeechWithBriefGapsStaysOneTurn() {
        let phrase = tone(900) + silence(240)
        let hits = run(silence(500) + (0..<8).flatMap { _ in phrase } + silence(600))
        #expect(hits.map(\.event) == [.started(recentFrames: 16), .ended])
    }

    @Test func onsetGapKeepsTheFirstSyllable() {
        let hits = run(silence(500) + tone(60) + silence(60) + tone(300) + silence(600))
        #expect(hits.first?.event == .started(recentFrames: 19))
        #expect(PilotSpeechGate.maxRecentFrames >= 19)
    }

    @Test func separateUtterancesEmitSeparateTurns() {
        let utterance = tone(400) + silence(600)
        let hits = run(silence(500) + utterance + utterance)
        #expect(hits.map(\.event) == [.started(recentFrames: 16), .ended, .started(recentFrames: 16), .ended])
    }
}
