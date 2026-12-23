import AppKit
import Combine
import SwiftUI

enum PilotApprovalKey {
    static let minimumReadingTime: TimeInterval = 0.5
    private static let returnKeyCodes: Set<UInt16> = [36, 76]
    private static let escapeKeyCode: UInt16 = 53

    static func answer(
        keyCode: UInt16, flags: NSEvent.ModifierFlags, isRepeat: Bool, elapsed: TimeInterval,
        isReturnArmed: Bool = true
    ) -> Bool? {
        guard !isRepeat, flags.isDisjoint(with: [.command, .control, .option, .shift]) else { return nil }
        if keyCode == escapeKeyCode { return false }
        return isReturnArmed && returnKeyCodes.contains(keyCode) && elapsed >= minimumReadingTime ? true : nil
    }
}

final class PilotPanel: NSPanel {
    private static let cornerRadius: CGFloat = 20
    private static let bottomInset: CGFloat = 24
    private static let originKey = "pilot.origin"

    var onHide: () -> Void = {}

    private let state: PilotViewState
    private let marker: Int64
    private var subscriptions: Set<AnyCancellable> = []
    private var restingOrigin: CGPoint?
    private var isPlacing = false
    private var isWorking = false
    private var confirmingSince: TimeInterval?
    private var isReturnArmed = false

    override var canBecomeKey: Bool { true }

    init(state: PilotViewState, marker: Int64) {
        self.state = state
        self.marker = marker
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: PilotView.width, height: 88),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = true
        animationBehavior = .none
        sharingType = .none
        appearance = NSAppearance(named: .darkAqua)
        contentView = makeContent()

        state.$phase.sink { [weak self] in self?.phaseWillChange(to: $0) }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: self)
            .sink { [weak self] _ in self?.rememberPosition() }
            .store(in: &subscriptions)
    }

    func show() {
        if !isVisible {
            restingOrigin = savedOrigin() ?? defaultOrigin()
            place(height: frame.height)
        }
        orderFrontRegardless()
        invalidateShadow()
    }

    func hide() {
        guard isVisible else { return }
        orderOut(nil)
        onHide()
    }

    func focusInput() {
        show()
        makeKey()
        state.requestFocus()
    }

    func releaseFocus() {
        guard isKeyWindow else { return }
        // The window server returns keyboard focus to the active app only once a key panel is ordered out.
        orderOut(nil)
        orderFrontRegardless()
    }

    override func resignKey() {
        super.resignKey()
        makeFirstResponder(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        guard !event.carriesMarker(marker) else { return }
        if event.type == .keyDown, let confirmingSince {
            let answer = PilotApprovalKey.answer(
                keyCode: event.keyCode, flags: event.modifierFlags, isRepeat: event.isARepeat,
                elapsed: event.timestamp - confirmingSince, isReturnArmed: isReturnArmed)
            guard let answer else {
                isReturnArmed = false
                return
            }
            releaseFocus()
            answer ? state.onApprove() : state.onDecline()
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        event.carriesMarker(marker) || super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if !state.isActive { hide() }
    }

    private func phaseWillChange(to phase: PilotPhase) {
        let wasWorking = isWorking
        isWorking = false
        confirmingSince = nil
        switch phase {
        case .working:
            isWorking = true
            if !wasWorking { releaseFocus() }
        case .confirming:
            confirmingSince = ProcessInfo.processInfo.systemUptime
            isReturnArmed = true
            show()
            makeKey()
        case .idle, .listening, .paused, .finished, .failed:
            break
        }
    }

    private func makeContent() -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = Self.cornerRadius
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor

        let backdrop = NSVisualEffectView()
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        // Behind-window blur ignores layer corner masks.
        backdrop.maskImage = Self.roundedMask

        let hosting = PilotHostingView(
            rootView: PilotView(
                state: state,
                takeFocus: { [weak self] in
                    guard let self, !isKeyWindow else { return }
                    focusInput()
                },
                releaseFocus: { [weak self] in self?.releaseFocus() },
                onHeightChange: { [weak self] height in
                    DispatchQueue.main.async { self?.place(height: height) }
                }))
        hosting.sizingOptions = []
        container.addPinnedSubview(backdrop)
        container.addPinnedSubview(hosting)
        return container
    }

    private func place(height: CGFloat) {
        let origin = restingOrigin ?? frame.origin
        let target = CGRect(x: origin.x, y: origin.y, width: PilotView.width, height: ceil(height))
        let area = Self.screen(containing: target)?.visibleFrame ?? NSScreen.underMouse.visibleFrame
        let clamped = PilotScreenLayout.clamp(target, to: area)
        guard clamped != frame else { return }
        isPlacing = true
        setFrame(clamped, display: true)
        isPlacing = false
        invalidateShadow()
    }

    private func rememberPosition() {
        guard !isPlacing, isVisible else { return }
        restingOrigin = frame.origin
        UserDefaults.standard.set(NSStringFromPoint(frame.origin), forKey: Self.originKey)
    }

    private func savedOrigin() -> CGPoint? {
        guard let saved = UserDefaults.standard.string(forKey: Self.originKey) else { return nil }
        let origin = NSPointFromString(saved)
        return Self.screen(containing: CGRect(origin: origin, size: frame.size)) == nil ? nil : origin
    }

    private func defaultOrigin() -> CGPoint {
        let visible = NSScreen.underMouse.visibleFrame
        return CGPoint(x: visible.midX - PilotView.width / 2, y: visible.minY + Self.bottomInset)
    }

    private static func screen(containing frame: CGRect) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
    }

    private static let roundedMask: NSImage = {
        let edge = cornerRadius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        image.resizingMode = .stretch
        return image
    }()
}

private final class PilotHostingView: NSHostingView<PilotView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
