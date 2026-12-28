import Foundation

struct PilotSpeechGate {
    enum Event: Equatable {
        case started(recentFrames: Int)
        case ended
    }

    static let sampleRate = 24_000
    static let frameMilliseconds = 20
    static let frameSamples = sampleRate * frameMilliseconds / 1000
    static let preRollFrames = 200 / frameMilliseconds
    static let minimumSpeechFrames = 120 / frameMilliseconds
    static let trailingSilenceFrames = (350 + frameMilliseconds - 1) / frameMilliseconds
    static let maxRecentFrames = preRollFrames + minimumSpeechFrames + (minimumSpeechFrames - 1) * maxOnsetGapFrames

    private static let maxOnsetGapFrames = 3
    private static let floorWindowFrames = 3000 / frameMilliseconds
    private static let startRatio: Float = 3
    private static let sustainRatio: Float = 2
    private static let minimumStartLevel: Float = 0.004
    private static let minimumSustainLevel: Float = 0.0025

    private(set) var isSpeaking = false
    private(set) var level: Float = 0
    private var history: [Float] = []
    private var framesSinceOnset = 0
    private var voicedFrames = 0
    private var quietFrames = 0

    mutating func process(_ frame: [Int16]) -> Event? {
        level = Self.rms(frame)
        let floor = history.min() ?? level
        history.append(level)
        if history.count > Self.floorWindowFrames { history.removeFirst() }
        return isSpeaking ? sustain(floor: floor) : detectOnset(floor: floor)
    }

    static func rms(_ frame: [Int16]) -> Float {
        guard !frame.isEmpty else { return 0 }
        let energy = frame.reduce(into: Float(0)) { sum, sample in
            let value = Float(sample) / 32768
            sum += value * value
        }
        return (energy / Float(frame.count)).squareRoot()
    }

    private mutating func detectOnset(floor: Float) -> Event? {
        let isVoiced = level > max(Self.minimumStartLevel, floor * Self.startRatio)
        guard isVoiced || voicedFrames > 0 else { return nil }
        framesSinceOnset += 1
        if isVoiced {
            voicedFrames += 1
            quietFrames = 0
        } else {
            quietFrames += 1
            if quietFrames > Self.maxOnsetGapFrames { resetCounters() }
            return nil
        }
        guard voicedFrames >= Self.minimumSpeechFrames else { return nil }
        let recentFrames = framesSinceOnset + Self.preRollFrames
        resetCounters()
        isSpeaking = true
        return .started(recentFrames: recentFrames)
    }

    private mutating func sustain(floor: Float) -> Event? {
        if level > max(Self.minimumSustainLevel, floor * Self.sustainRatio) {
            quietFrames = 0
            return nil
        }
        quietFrames += 1
        guard quietFrames >= Self.trailingSilenceFrames else { return nil }
        resetCounters()
        isSpeaking = false
        return .ended
    }

    private mutating func resetCounters() {
        framesSinceOnset = 0
        voicedFrames = 0
        quietFrames = 0
    }
}
