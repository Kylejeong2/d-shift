import AppKit
import Combine

struct PilotScreenLayout: Equatable {
    static let maxGlide: TimeInterval = 0.12
    private static let edgeInset: CGFloat = 8

    let screens: [CGRect]

    private var primaryHeight: CGFloat { screens.first?.maxY ?? 0 }

    func toAppKit(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    func toAppKit(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
    }

    func toLocal(_ point: CGPoint, screen: CGRect) -> CGPoint {
        let point = toAppKit(point)
        return CGPoint(x: point.x - screen.minX, y: point.y - screen.minY)
    }

    func toLocal(_ frame: CGRect, screen: CGRect) -> CGRect {
        toAppKit(frame).offsetBy(dx: -screen.minX, dy: -screen.minY)
    }

    func screenIndex(for frame: CGRect) -> Int? {
        let frame = toAppKit(frame)
        if let index = screens.firstIndex(where: { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }) {
            return index
        }
        func overlap(_ index: Int) -> CGFloat {
            let shared = screens[index].intersection(frame)
            return shared.width * shared.height
        }
        return screens.indices.filter { overlap($0) > 0 }.max { overlap($0) < overlap($1) }
    }

    static func glideDuration(from start: CGPoint, to end: CGPoint) -> TimeInterval {
        let distance = hypot(end.x - start.x, end.y - start.y)
        return distance < 1 ? 0 : min(maxGlide, 0.05 + distance / 8000)
    }

    static func arrow(to target: CGRect, in bounds: CGRect) -> (tail: CGPoint, tip: CGPoint) {
        let horizontal: CGFloat = target.midX < bounds.midX ? 1 : -1
        let vertical: CGFloat = target.midY < bounds.midY ? 1 : -1
        let edge = vertical > 0 ? target.maxY : target.minY
        let tip = CGPoint(x: target.midX, y: edge + vertical * 4)
        return (CGPoint(x: tip.x + horizontal * 56, y: tip.y + vertical * 72), tip)
    }

    static func labelFrame(size: CGSize, around anchor: CGRect, in bounds: CGRect, above: Bool) -> CGRect {
        let area = bounds.insetBy(dx: edgeInset, dy: edgeInset)
        let higher = anchor.maxY + edgeInset
        let lower = anchor.minY - edgeInset - size.height
        let fitsAbove = higher + size.height <= area.maxY
        let y = above ? (fitsAbove ? higher : lower) : (lower >= area.minY ? lower : higher)
        return clamp(CGRect(origin: CGPoint(x: anchor.midX - size.width / 2, y: y), size: size), to: area)
    }

    static func clamp(_ frame: CGRect, to area: CGRect) -> CGRect {
        CGRect(
            x: max(area.minX, min(frame.minX, area.maxX - frame.width)),
            y: max(area.minY, min(frame.minY, area.maxY - frame.height)),
            width: frame.width, height: frame.height)
    }
}

@MainActor
final class PilotStage {
    private var layout = PilotScreenLayout(screens: [])
    private var overlays: [StageOverlay] = []
    private var annotations: [PilotAnnotation] = []
    private var cursor: CGPoint?
    private var screenObserver: AnyCancellable?

    func moveCursor(to point: CGPoint) {
        _ = glideCursor(to: point)
    }

    func click(at point: CGPoint) {
        guard let glide = glideCursor(to: point) else { return }
        for overlay in overlays {
            overlay.ripple(at: layout.toLocal(point, screen: overlay.screen), after: glide, isReduced: reduceMotion)
        }
    }

    func hideCursor() {
        cursor = nil
        overlays.forEach { $0.hideCursor() }
        updateVisibility()
    }

    func add(_ annotation: PilotAnnotation) {
        let frame = annotation.frame
        guard [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite) else { return }
        prepare()
        annotations.append(annotation)
        draw(annotation)
        updateVisibility()
    }

    func clearAnnotations() {
        annotations = []
        overlays.forEach { $0.clearAnnotations() }
        updateVisibility()
    }

    func tearDown() {
        screenObserver = nil
        overlays.forEach { $0.close() }
        overlays = []
        annotations = []
        cursor = nil
    }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func glideCursor(to point: CGPoint) -> TimeInterval? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        prepare()
        let glide = cursor.map { reduceMotion ? 0 : PilotScreenLayout.glideDuration(from: $0, to: point) } ?? 0
        cursor = point
        for overlay in overlays {
            overlay.moveCursor(to: layout.toLocal(point, screen: overlay.screen), duration: glide)
        }
        updateVisibility()
        return glide
    }

    private func prepare() {
        guard overlays.isEmpty else { return }
        buildOverlays()
        screenObserver = NotificationCenter.default
            .publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.rebuild() }
    }

    private func buildOverlays() {
        let screens = NSScreen.screens
        layout = PilotScreenLayout(screens: screens.map(\.frame))
        overlays = screens.map { StageOverlay(screen: $0.frame, scale: $0.backingScaleFactor) }
    }

    private func rebuild() {
        overlays.forEach { $0.close() }
        buildOverlays()
        annotations.forEach(draw)
        if let cursor {
            overlays.forEach { $0.moveCursor(to: layout.toLocal(cursor, screen: $0.screen), duration: 0) }
        }
        updateVisibility()
    }

    private func draw(_ annotation: PilotAnnotation) {
        guard let index = layout.screenIndex(for: annotation.frame) else { return }
        let overlay = overlays[index]
        overlay.add(
            annotation, frame: layout.toLocal(annotation.frame, screen: overlay.screen), fades: !reduceMotion)
    }

    private func updateVisibility() {
        overlays.forEach { $0.setVisible(cursor != nil || !annotations.isEmpty) }
    }
}

@MainActor
private final class StageOverlay {
    private static let lineWidth: CGFloat = 4
    private static let rippleDuration: TimeInterval = 0.35
    private static let maxLabelWidth: CGFloat = 320
    private static let labelPadding = CGSize(width: 10, height: 6)

    let screen: CGRect
    private let scale: CGFloat
    private let window: NSPanel
    private let annotationLayer = CALayer()
    private let rippleLayer = CAShapeLayer()
    private let cursorLayer = CAShapeLayer()

    private var bounds: CGRect { CGRect(origin: .zero, size: screen.size) }

    init(screen: CGRect, scale: CGFloat) {
        self.screen = screen
        self.scale = scale
        window = NSPanel(
            contentRect: screen, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.sharingType = .none

        let view = NSView(frame: CGRect(origin: .zero, size: screen.size))
        view.wantsLayer = true
        window.contentView = view
        window.setFrame(screen, display: false)

        let pointer = CGMutablePath()
        pointer.addLines(between: [
            .zero, CGPoint(x: 5.5, y: -18), CGPoint(x: 9, y: -10), CGPoint(x: 17, y: -6.5),
        ])
        pointer.closeSubpath()
        cursorLayer.path = pointer
        cursorLayer.fillColor = NSColor.systemBlue.cgColor
        cursorLayer.strokeColor = NSColor.white.cgColor
        cursorLayer.lineWidth = 2
        cursorLayer.lineJoin = .round
        cursorLayer.shadowOpacity = 0.4
        cursorLayer.shadowRadius = 3
        cursorLayer.shadowOffset = CGSize(width: 0, height: -1)
        cursorLayer.isHidden = true

        rippleLayer.path = CGPath(ellipseIn: CGRect(x: -22, y: -22, width: 44, height: 44), transform: nil)
        rippleLayer.fillColor = NSColor.systemBlue.withAlphaComponent(0.25).cgColor
        rippleLayer.strokeColor = NSColor.white.cgColor
        rippleLayer.lineWidth = 2
        rippleLayer.opacity = 0

        for layer in [annotationLayer, rippleLayer, cursorLayer] {
            layer.contentsScale = scale
            view.layer?.addSublayer(layer)
        }
    }

    func setVisible(_ isVisible: Bool) {
        guard isVisible != window.isVisible else { return }
        if isVisible { window.orderFrontRegardless() } else { window.orderOut(nil) }
    }

    func close() {
        window.close()
    }

    func moveCursor(to point: CGPoint, duration: TimeInterval) {
        let start = cursorLayer.presentation()?.position ?? cursorLayer.position
        withoutActions {
            cursorLayer.position = point
            cursorLayer.isHidden = false
        }
        cursorLayer.removeAnimation(forKey: "glide")
        guard duration > 0 else { return }
        let glide = CABasicAnimation(keyPath: "position")
        glide.fromValue = start
        glide.toValue = point
        glide.duration = duration
        glide.timingFunction = CAMediaTimingFunction(name: .easeOut)
        cursorLayer.add(glide, forKey: "glide")
    }

    func hideCursor() {
        withoutActions { cursorLayer.isHidden = true }
        cursorLayer.removeAllAnimations()
        rippleLayer.removeAllAnimations()
    }

    func ripple(at point: CGPoint, after delay: TimeInterval, isReduced: Bool) {
        withoutActions { rippleLayer.position = point }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = isReduced ? 1 : 0.3
        grow.toValue = 1
        let ripple = CAAnimationGroup()
        ripple.animations = [fade, grow]
        ripple.duration = Self.rippleDuration
        ripple.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ripple.beginTime = rippleLayer.convertTime(CACurrentMediaTime(), from: nil) + delay
        rippleLayer.add(ripple, forKey: "ripple")
    }

    func clearAnnotations() {
        withoutActions { annotationLayer.sublayers = nil }
    }

    func add(_ annotation: PilotAnnotation, frame: CGRect, fades: Bool) {
        let group = CALayer()
        var labelAnchor = frame
        var isLabelAbove = false
        switch annotation.shape {
        case .circle:
            labelAnchor = frame.insetBy(dx: -8, dy: -8)
            stroke(CGPath(ellipseIn: labelAnchor, transform: nil), in: group)
        case .box:
            labelAnchor = frame.insetBy(dx: -4, dy: -4)
            stroke(NSBezierPath(roundedRect: labelAnchor, xRadius: 8, yRadius: 8).cgPath, in: group)
        case .arrow:
            let (tail, tip) = PilotScreenLayout.arrow(to: frame, in: bounds)
            stroke(Self.arrowPath(from: tail, to: tip), in: group)
            labelAnchor = CGRect(origin: tail, size: .zero)
            isLabelAbove = tail.y > tip.y
        case .text:
            break
        }
        if !annotation.text.isEmpty {
            let isText = annotation.shape == .text
            addLabel(annotation.text, to: group) { size in
                isText
                    ? PilotScreenLayout.clamp(
                        CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height),
                        to: self.bounds.insetBy(dx: 8, dy: 8))
                    : PilotScreenLayout.labelFrame(
                        size: size, around: labelAnchor, in: self.bounds, above: isLabelAbove)
            }
        }
        withoutActions { annotationLayer.addSublayer(group) }
        guard fades else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.15
        group.add(fade, forKey: "fade")
    }

    private func stroke(_ path: CGPath, in group: CALayer) {
        let styles = [
            (NSColor.black.withAlphaComponent(0.6), Self.lineWidth + 3), (NSColor.systemOrange, Self.lineWidth),
        ]
        for (color, width) in styles {
            let layer = CAShapeLayer()
            layer.path = path
            layer.fillColor = nil
            layer.strokeColor = color.cgColor
            layer.lineWidth = width
            layer.lineCap = .round
            layer.lineJoin = .round
            layer.contentsScale = scale
            group.addSublayer(layer)
        }
    }

    private func addLabel(_ text: String, to group: CALayer, place: (CGSize) -> CGRect) {
        let string = NSAttributedString(
            string: String(text.prefix(240)),
            attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.white])
        let measured = string.boundingRect(
            with: CGSize(width: Self.maxLabelWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).size
        let padding = Self.labelPadding
        let textSize = CGSize(width: ceil(measured.width) + 2, height: ceil(measured.height) + 2)
        let background = CALayer()
        background.frame = place(
            CGSize(width: textSize.width + padding.width * 2, height: textSize.height + padding.height * 2))
        background.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        background.borderColor = NSColor.white.withAlphaComponent(0.3).cgColor
        background.borderWidth = 1
        background.cornerRadius = 8
        let label = CATextLayer()
        label.string = string
        label.isWrapped = true
        label.contentsScale = scale
        label.frame = CGRect(origin: CGPoint(x: padding.width, y: padding.height), size: textSize)
        background.addSublayer(label)
        group.addSublayer(background)
    }

    private static func arrowPath(from tail: CGPoint, to tip: CGPoint) -> CGPath {
        let path = CGMutablePath()
        path.move(to: tail)
        path.addLine(to: tip)
        let angle = atan2(tail.y - tip.y, tail.x - tip.x)
        path.move(to: CGPoint(x: tip.x + cos(angle + 0.5) * 18, y: tip.y + sin(angle + 0.5) * 18))
        path.addLine(to: tip)
        path.addLine(to: CGPoint(x: tip.x + cos(angle - 0.5) * 18, y: tip.y + sin(angle - 0.5) * 18))
        return path
    }

    private func withoutActions(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }
}
