import AppKit

extension NSEvent {
    func carriesMarker(_ marker: Int64) -> Bool {
        marker != 0 && cgEvent?.getIntegerValueField(.eventSourceUserData) == marker
    }
}

struct PilotTakeoverDetector {
    enum Input { case movement(CGFloat), press, escape }
    enum Outcome { case ignore, takeover, stop }

    static let movementThreshold: CGFloat = 12
    static let movementWindow: TimeInterval = 0.25
    static let escapeWindow: TimeInterval = 0.5

    private var movements: [(timestamp: TimeInterval, distance: CGFloat)] = []
    private var lastEscapeAt: TimeInterval?

    mutating func handle(_ input: Input, isOwnWindow: Bool, at timestamp: TimeInterval) -> Outcome {
        if case .escape = input {
            if let lastEscapeAt, timestamp - lastEscapeAt <= Self.escapeWindow {
                self.lastEscapeAt = nil
                return .stop
            }
            lastEscapeAt = timestamp
            return isOwnWindow ? .ignore : .takeover
        }
        guard !isOwnWindow else { return .ignore }
        guard case .movement(let distance) = input else {
            lastEscapeAt = nil
            return .takeover
        }
        movements.removeAll { timestamp - $0.timestamp > Self.movementWindow }
        movements.append((timestamp, distance))
        guard movements.reduce(0, { $0 + $1.distance }) > Self.movementThreshold else { return .ignore }
        movements.removeAll()
        return .takeover
    }
}

@MainActor
final class PilotTakeover {
    private static let escapeKeyCode: UInt16 = 53

    private let marker: Int64
    private let onStop: @MainActor () -> Void
    private var onTakeover: (@MainActor () -> Void)?
    private var monitor: EventMonitor?
    private var detector = PilotTakeoverDetector()

    init(marker: Int64, onStop: @escaping @MainActor () -> Void) {
        self.marker = marker
        self.onStop = onStop
    }

    func start(onTakeover: @escaping @MainActor () -> Void) {
        self.onTakeover = onTakeover
        detector = PilotTakeoverDetector()
        monitor = EventMonitor(matching: [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseDown, .rightMouseDown,
            .otherMouseDown, .scrollWheel, .keyDown,
        ]) { [weak self] in self?.handle($0) }
    }

    func stop() {
        monitor = nil
        onTakeover = nil
    }

    private func handle(_ event: NSEvent) {
        guard !event.carriesMarker(marker), let input = Self.input(for: event) else { return }
        switch detector.handle(input, isOwnWindow: Self.isAimedAtOwnWindow(event), at: event.timestamp) {
        case .ignore: break
        case .takeover: onTakeover?()
        case .stop: onStop()
        }
    }

    static func input(for event: NSEvent) -> PilotTakeoverDetector.Input? {
        switch event.type {
        case .keyDown where event.keyCode == escapeKeyCode:
            return event.isARepeat ? nil : .escape
        case .scrollWheel:
            // Trackpads keep sending momentum events after the fingers lift.
            let isMoving = event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0
            return isMoving && event.momentumPhase.isEmpty ? .press : nil
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return .movement(hypot(event.deltaX, event.deltaY))
        default:
            return .press
        }
    }

    private static func isAimedAtOwnWindow(_ event: NSEvent) -> Bool {
        if event.window != nil { return true }
        guard event.type != .keyDown else { return false }
        let point = event.locationInWindow
        return NSApp.windows.contains { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(point) }
    }
}
