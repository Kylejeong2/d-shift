import AppKit

struct DoubleTapDetector {
    enum Kind { case flagsChanged, keyDown, mouseDown }

    private static let maxTapDuration: TimeInterval = 0.25
    private static let maxGapBetweenTaps: TimeInterval = 0.4
    private static let optionKeyCodes: Set<UInt16> = [58, 61]

    private var downAt: TimeInterval?
    private var lastTapAt: TimeInterval?
    private var isSpoiled = false

    mutating func handle(
        kind: Kind, keyCode: UInt16, flags: NSEvent.ModifierFlags, timestamp: TimeInterval
    ) -> Bool {
        let held = flags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        let isOptionEvent = kind == .flagsChanged && Self.optionKeyCodes.contains(keyCode)
        if isOptionEvent, held == .option, downAt == nil, !isSpoiled {
            downAt = timestamp
            return false
        }
        guard isOptionEvent, held.isEmpty, let start = downAt, timestamp - start < Self.maxTapDuration else {
            reset(isSpoiled: held.contains(.option))
            return false
        }
        if let lastTapAt, timestamp - lastTapAt < Self.maxGapBetweenTaps {
            reset(isSpoiled: false)
            return true
        }
        downAt = nil
        lastTapAt = timestamp
        return false
    }

    private mutating func reset(isSpoiled: Bool) {
        downAt = nil
        lastTapAt = nil
        self.isSpoiled = isSpoiled
    }
}

final class DoubleTapMonitor {
    private let marker: Int64
    private let onTrigger: () -> Void
    private var monitor: EventMonitor?
    private var detector = DoubleTapDetector()

    init(marker: Int64 = 0, onTrigger: @escaping () -> Void) {
        self.marker = marker
        self.onTrigger = onTrigger
    }

    func start() {
        monitor = EventMonitor(
            matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] in self?.handle($0) }
    }

    private func handle(_ event: NSEvent) {
        guard !event.carriesMarker(marker) else { return }
        let kind: DoubleTapDetector.Kind =
            switch event.type {
            case .flagsChanged: .flagsChanged
            case .keyDown: .keyDown
            default: .mouseDown
            }
        // AppKit raises an exception when keyCode is read from a mouse event.
        let keyCode = kind == .mouseDown ? 0 : event.keyCode
        if detector.handle(kind: kind, keyCode: keyCode, flags: event.modifierFlags, timestamp: event.timestamp) {
            onTrigger()
        }
    }
}
