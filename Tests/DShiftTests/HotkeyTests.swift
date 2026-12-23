import AppKit
import Testing

@testable import DShift

@MainActor
struct HotkeyTests {
    private static let leftShift: UInt16 = 56
    private static let rightShift: UInt16 = 60
    private static let letterA: UInt16 = 0

    private static func event(
        _ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, at time: TimeInterval, key: UInt16 = leftShift
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: 1000 + time, windowNumber: 0,
                context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: key))
    }

    // MARK: - Double Shift

    private static func taps(_ times: [(down: TimeInterval, up: TimeInterval)], key: UInt16 = leftShift) throws
        -> [NSEvent]
    {
        try times.flatMap {
            [
                try event(.flagsChanged, .shift, at: $0.down, key: key),
                try event(.flagsChanged, [], at: $0.up, key: key),
            ]
        }
    }

    private static func doubleShifts(in events: [NSEvent]) -> Int {
        var count = 0
        let monitor = DoubleShiftMonitor { count += 1 }
        events.forEach(monitor.handle)
        return count
    }

    @Test func twoQuickTapsTrigger() throws {
        #expect(Self.doubleShifts(in: try Self.taps([(0, 0.1), (0.2, 0.3)])) == 1)
        #expect(Self.doubleShifts(in: try Self.taps([(0, 0.1), (0.2, 0.3)], key: Self.rightShift)) == 1)
    }

    @Test func singleSlowOrHeldTapsDoNot() throws {
        #expect(Self.doubleShifts(in: try Self.taps([(0, 0.1)])) == 0)
        #expect(Self.doubleShifts(in: try Self.taps([(0, 0.1), (1, 1.1)])) == 0)
        #expect(Self.doubleShifts(in: try Self.taps([(0, 0.5), (0.6, 0.7)])) == 0)
    }

    @Test func threeTapsTriggerOnceAndFourTwice() throws {
        let four: [(TimeInterval, TimeInterval)] = [(0, 0.05), (0.1, 0.15), (0.2, 0.25), (0.3, 0.35)]
        #expect(Self.doubleShifts(in: try Self.taps(Array(four.prefix(3)))) == 1)
        #expect(Self.doubleShifts(in: try Self.taps(four)) == 2)
    }

    @Test func typingCapitalsDoesNotTrigger() throws {
        let events = [
            try Self.event(.flagsChanged, .shift, at: 0), try Self.event(.keyDown, .shift, at: 0.05, key: Self.letterA),
            try Self.event(.flagsChanged, [], at: 0.1), try Self.event(.flagsChanged, .shift, at: 0.15),
            try Self.event(.keyDown, .shift, at: 0.2, key: Self.letterA), try Self.event(.flagsChanged, [], at: 0.25),
        ]
        #expect(Self.doubleShifts(in: events) == 0)
    }

    @Test func shiftWithAnotherModifierDoesNotTrigger() throws {
        let tap = [
            try Self.event(.flagsChanged, [.command, .shift], at: 0), try Self.event(.flagsChanged, [], at: 0.05),
        ]
        #expect(Self.doubleShifts(in: tap + tap) == 0)
    }

    @Test func capsLockBeingOnDoesNotBlockIt() throws {
        let events = try [(0, true), (0.05, false), (0.1, true), (0.15, false)].map { time, isDown in
            try Self.event(.flagsChanged, isDown ? [.shift, .capsLock] : .capsLock, at: time)
        }
        #expect(Self.doubleShifts(in: events) == 1)
    }

    // MARK: - Control + Shift

    private static func chords(in events: [NSEvent]) -> Int {
        var count = 0
        let monitor = ModifierChordMonitor { count += 1 }
        events.forEach(monitor.handle)
        return count
    }

    private static func chord(at start: TimeInterval = 0, holding duration: TimeInterval = 0.2) throws -> [NSEvent] {
        [
            try event(.flagsChanged, .control, at: start),
            try event(.flagsChanged, [.control, .shift], at: start + 0.05),
            try event(.flagsChanged, .shift, at: start + 0.05 + duration),
            try event(.flagsChanged, [], at: start + 0.06 + duration),
        ]
    }

    @Test func tappingTheChordTriggersEachTime() throws {
        #expect(Self.chords(in: try Self.chord()) == 1)
        #expect(Self.chords(in: try Self.chord() + Self.chord(at: 1)) == 2)
    }

    @Test func holdingTheChordDoesNotTrigger() throws {
        #expect(Self.chords(in: try Self.chord(holding: 1)) == 0)
    }

    @Test func shortcutsThatUseTheChordDoNotTrigger() throws {
        var withKey = try Self.chord()
        withKey.insert(try Self.event(.keyDown, [.control, .shift], at: 0.1, key: 48), at: 2)
        #expect(Self.chords(in: withKey) == 0)

        var withCommand = try Self.chord()
        withCommand.insert(try Self.event(.flagsChanged, [.control, .shift, .command], at: 0.1), at: 2)
        #expect(Self.chords(in: withCommand) == 0)
        #expect(Self.chords(in: try withCommand + Self.chord(at: 1)) == 1)
    }
}
