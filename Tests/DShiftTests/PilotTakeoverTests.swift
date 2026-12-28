import AppKit
import Testing

@testable import DShift

struct PilotTakeoverTests {
    @Test func jitterIsIgnoredButRealMovementTakesOver() {
        var detector = PilotTakeoverDetector()
        #expect(detector.handle(.movement(6), isOwnWindow: false, at: 1) == .ignore)
        #expect(detector.handle(.movement(6), isOwnWindow: false, at: 1.1) == .ignore)
        #expect(detector.handle(.movement(1), isOwnWindow: false, at: 1.2) == .takeover)
        #expect(detector.handle(.movement(1), isOwnWindow: false, at: 1.21) == .ignore)
    }

    @Test func slowMovementExpires() {
        var detector = PilotTakeoverDetector()
        for step in 0..<10 {
            #expect(detector.handle(.movement(8), isOwnWindow: false, at: Double(step) * 0.3) == .ignore)
        }
    }

    @Test func pressesTakeOverUnlessAimedAtOwnWindows() {
        var detector = PilotTakeoverDetector()
        #expect(detector.handle(.press, isOwnWindow: false, at: 1) == .takeover)
        #expect(detector.handle(.press, isOwnWindow: true, at: 2) == .ignore)
        #expect(detector.handle(.movement(100), isOwnWindow: true, at: 3) == .ignore)
        #expect(detector.handle(.movement(1), isOwnWindow: false, at: 3.1) == .ignore)
    }

    @Test func escapeTwiceStopsEverywhere() {
        for isOwnWindow in [true, false] {
            var detector = PilotTakeoverDetector()
            #expect(detector.handle(.escape, isOwnWindow: isOwnWindow, at: 1) == (isOwnWindow ? .ignore : .takeover))
            #expect(detector.handle(.escape, isOwnWindow: isOwnWindow, at: 1.4) == .stop)
            #expect(detector.handle(.escape, isOwnWindow: isOwnWindow, at: 1.5) != .stop)
        }
    }

    @Test func separatedEscapesDoNotStop() {
        var detector = PilotTakeoverDetector()
        #expect(detector.handle(.escape, isOwnWindow: false, at: 1) == .takeover)
        #expect(detector.handle(.escape, isOwnWindow: false, at: 1.6) == .takeover)
        #expect(detector.handle(.press, isOwnWindow: false, at: 1.7) == .takeover)
        #expect(detector.handle(.escape, isOwnWindow: false, at: 1.8) == .takeover)
    }

    @Test func recognizesOnlyItsOwnMarker() throws {
        let source = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        let plain = try #require(NSEvent(cgEvent: source))
        #expect(!plain.carriesMarker(42))
        #expect(!plain.carriesMarker(0))
        source.setIntegerValueField(.eventSourceUserData, value: 42)
        let marked = try #require(NSEvent(cgEvent: source))
        #expect(marked.carriesMarker(42))
        #expect(!marked.carriesMarker(7))
    }
}
