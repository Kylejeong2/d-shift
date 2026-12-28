import AppKit
import Testing

@testable import DShift

struct DoubleTapTests {
    private typealias Step = (DoubleTapDetector.Kind, UInt16, NSEvent.ModifierFlags, TimeInterval)

    private func triggers(_ steps: [Step]) -> Int {
        var detector = DoubleTapDetector()
        return steps.filter { detector.handle(kind: $0.0, keyCode: $0.1, flags: $0.2, timestamp: $0.3) }.count
    }

    private func tap(_ keyCode: UInt16 = 58, at time: TimeInterval, held: TimeInterval = 0.05) -> [Step] {
        [(.flagsChanged, keyCode, .option, time), (.flagsChanged, keyCode, [], time + held)]
    }

    @Test func twoQuickTapsTriggerOnce() {
        #expect(triggers(tap(at: 1) + tap(at: 1.2)) == 1)
        #expect(triggers(tap(58, at: 1) + tap(61, at: 1.2)) == 1)
        #expect(triggers(tap(at: 1) + tap(at: 1.2) + tap(at: 1.4)) == 1)
    }

    @Test func slowOrSingleTapsDoNot() {
        #expect(triggers(tap(at: 0.1)) == 0)
        #expect(triggers(tap(at: 1) + tap(at: 1.5)) == 0)
        #expect(triggers(tap(at: 1, held: 0.3) + tap(at: 1.35)) == 0)
    }

    @Test func anythingInBetweenResets() {
        #expect(triggers(tap(at: 1) + [(.keyDown, 0, [], 1.1)] + tap(at: 1.2)) == 0)
        #expect(triggers(tap(at: 1) + [(.mouseDown, 0, [], 1.1)] + tap(at: 1.2)) == 0)
        let shift: [Step] = [(.flagsChanged, 56, .shift, 1.08), (.flagsChanged, 56, [], 1.1)]
        #expect(triggers(tap(at: 1) + shift + tap(at: 1.2)) == 0)
    }

    @Test func usingOptionAsAModifierDoesNotCount() {
        let shortcut: [Step] = [
            (.flagsChanged, 58, .option, 1), (.keyDown, 0, .option, 1.05), (.flagsChanged, 58, [], 1.1),
        ]
        #expect(triggers(shortcut + tap(at: 1.2)) == 0)
        let bothKeys: [Step] = [
            (.flagsChanged, 58, .option, 1), (.flagsChanged, 61, .option, 1.05),
            (.flagsChanged, 58, .option, 1.1), (.flagsChanged, 61, [], 1.15),
        ]
        #expect(triggers(bothKeys + tap(at: 1.2)) == 0)
    }

    @Test func worksRightAfterAnArrowKeyAndWithCapsLock() {
        #expect(triggers([(.keyDown, 123, [.numericPad, .function], 0.9)] + tap(at: 1) + tap(at: 1.2)) == 1)
        let capsTaps = (tap(at: 1) + tap(at: 1.2)).map { ($0.0, $0.1, $0.2.union(.capsLock), $0.3) }
        #expect(triggers(capsTaps) == 1)
    }
}
