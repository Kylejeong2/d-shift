import AppKit
import ApplicationServices

@MainActor
final class PilotMac: PilotEnvironment {
    private struct ScreenWindow {
        let pid: pid_t
        let owner: String
        let layer: Int
        let frame: CGRect
    }

    private struct Owner {
        let pid: pid_t
        let name: String
        let bundleID: String

        var isBlocked: Bool { PilotPolicy.isBlocked(bundleID: bundleID, name: name) }
    }

    private static let minElementsWithoutImage = 12

    var willAct: ((CGPoint) -> Void)?
    let feed = PilotScreenFeed()
    private var index: PilotAXIndex?
    private var lastObservation: PilotObservation?
    private var inspected: (action: PilotAction, verdict: PilotVerdict)?

    /// Starts the capture stream ahead of the first observation. Pilot works without it when it is unavailable.
    func start() async {
        guard let app = targetApp() else { return }
        let pid = app.processIdentifier
        let window = Self.windows().first { $0.pid == pid && $0.layer == 0 }
        await feed.start(display: PilotScreenFeed.display(containing: window?.frame ?? .zero))
    }

    func stop() async {
        await feed.stop()
        index = nil
        lastObservation = nil
        inspected = nil
    }

    func observe(includeImage: Bool) async throws -> PilotObservation {
        guard AXIsProcessTrusted() else { throw PilotError.missingPermission("Accessibility") }
        guard let app = targetApp() else { throw PilotError.invalidAction("no app is in focus") }
        let isPrivate = PilotPolicy.isPrivate(bundleID: app.bundleIdentifier ?? "", name: app.localizedName ?? "")
        if isPrivate {
            index = nil
            lastObservation = nil
            return PilotObservation(
                appName: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "", windowTitle: "",
                tree: "(Pilot never reads password managers. Open another app.)", elements: [:])
        }

        let captured = await Task.detached(priority: .userInitiated) { PilotAXIndex.capture(app: app) }.value
        try Task.checkCancellation()
        var observation = PilotObservation(
            appName: captured.appName, bundleID: captured.bundleID, windowTitle: captured.windowTitle,
            tree: captured.tree, elements: captured.elements, focusedElement: captured.focusedElement,
            space: captured.space)

        await feed.start(display: captured.displayID)
        let needsImage = includeImage || captured.elements.count < Self.minElementsWithoutImage
        if needsImage, feed.space == captured.space { observation.jpeg = await feed.latestJPEG() }
        try Task.checkCancellation()

        index = captured
        lastObservation = observation
        return observation
    }

    /// The last observation updated with what the action would hit right now. Call it before each policy verdict.
    func inspect(for action: PilotAction) async -> PilotObservation {
        let live = await liveObservation(for: action)
        inspected = (action, PilotPolicy.verdict(for: action, in: live))
        return live
    }

    func perform(_ action: PilotAction) async throws {
        switch action {
        case .look, .annotate, .clearAnnotations: return
        case .wait(let milliseconds): try await Task.sleep(for: .milliseconds(milliseconds))
        case .openApp(let name): try await openApp(name)
        case .openURL(let url):
            try Task.checkCancellation()
            guard NSWorkspace.shared.open(url) else { throw PilotError.invalidAction("the URL could not be opened") }
        case .press(let id): try await press(id, action: action)
        case .setValue(let id, let text): try await setValue(id, text: text, action: action)
        case .click(let point, let count, let rightButton):
            let space = try await check(action)
            let target = space.toScreen(point)
            willAct?(target)
            try await PilotHands.click(at: target, count: count, rightButton: rightButton)
        case .drag(let from, let to):
            let space = try await check(action)
            willAct?(space.toScreen(from))
            try await PilotHands.drag(from: space.toScreen(from), to: space.toScreen(to))
        case .scroll(let point, let dx, let dy):
            let center = index?.windowFrame.map { CGPoint(x: $0.midX, y: $0.midY) }
            let space = try await check(action)
            guard let target = point.map(space.toScreen) ?? center else {
                throw PilotError.invalidAction("scroll needs x and y")
            }
            if point == nil { try await guardOwner(at: target) }
            try Task.checkCancellation()
            willAct?(target)
            try await PilotHands.scroll(at: target, dx: dx, dy: dy)
        case .type(let text):
            try PilotHands.validate(text)
            try await takeKeyboard()
            _ = try await check(action)
            try await PilotHands.type(text)
        case .key(let keys):
            let combo = try PilotKeyCombo(keys)
            try await takeKeyboard()
            _ = try await check(action)
            try PilotHands.press(combo)
        }
    }

    func settle() async {
        let start = ContinuousClock.now
        while !Task.isCancelled {
            let now = ContinuousClock.now
            let sinceChange = feed.lastChangeAt.map { now - $0 }
            if Self.hasSettled(elapsed: now - start, sinceChange: sinceChange) { return }
            try? await Task.sleep(for: .milliseconds(8))
        }
    }

    /// Without a capture stream there is no change signal, so `sinceChange` is nil and a short fixed wait applies.
    nonisolated static func hasSettled(elapsed: Duration, sinceChange: Duration?) -> Bool {
        if elapsed >= .milliseconds(600) { return true }
        if elapsed < .milliseconds(30) { return false }
        guard let sinceChange else { return elapsed >= .milliseconds(120) }
        return sinceChange >= .milliseconds(80)
    }

    private func press(_ id: Int, action: PilotAction) async throws {
        let handle = try self.handle(id)
        _ = try await check(action)
        let target = try await clickPoint(id, handle: handle)
        try Task.checkCancellation()
        willAct?(target)
        let result = try await Self.inBackground {
            AXUIElementSetMessagingTimeout(handle.node, 0.5)
            return AXUIElementPerformAction(handle.node, kAXPressAction as CFString)
        }
        switch result {
        // Opening a menu or modal dialog blocks the reply, so a timeout usually means the press was delivered.
        case .success, .cannotComplete: return
        case .invalidUIElement: throw PilotError.elementNotFound(id)
        case .apiDisabled: throw PilotError.missingPermission("Accessibility")
        default:
            try await guardOwner(at: target)
            try await PilotHands.click(at: target)
        }
    }

    /// Runs blocking accessibility calls off the main actor. Detached tasks ignore their caller's cancellation, so it is
    /// passed on and checked again right before the work.
    private nonisolated static func inBackground<Value: Sendable>(
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try work()
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func setValue(_ id: Int, text: String, action: PilotAction) async throws {
        let handle = try self.handle(id)
        _ = try await check(action)
        let target = try await clickPoint(id, handle: handle)
        try Task.checkCancellation()
        willAct?(target)
        if try await Self.inBackground({ try Self.assign(text, to: handle.node) }) { return }
        guard let role = index?.elements[id]?.role, Self.canType(text, into: role) else {
            throw PilotError.invalidAction("element \(id) cannot be set to this text")
        }

        try await takeKeyboard()
        if !(try await focus(handle.node)) {
            try await guardOwner(at: target)
            try await PilotHands.click(at: target)
            try await Task.sleep(for: .milliseconds(8))
            guard try await focus(handle.node) else {
                throw PilotError.invalidAction("element \(id) did not take focus")
            }
        }
        try Task.checkCancellation()
        try PilotHands.press(PilotKeyCombo("cmd+a"))
        if text.isEmpty {
            try PilotHands.press(PilotKeyCombo("delete"))
        } else {
            try await PilotHands.type(text)
        }
    }

    /// Whether set_value may click an element and type when its value can't be set directly.
    nonisolated static func canType(_ text: String, into role: String) -> Bool {
        PilotAXIndex.entryRoles.contains(role) && !text.contains { $0.isNewline || $0 == "\t" }
    }

    private nonisolated static func assign(_ text: String, to node: AXUIElement) throws -> Bool {
        AXUIElementSetMessagingTimeout(node, 0.5)
        func current() -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(node, kAXValueAttribute as CFString, &value) == .success ? value : nil
        }
        if current() is NSNumber, let number = Double(text) {
            let wanted = NSNumber(value: number)
            try Task.checkCancellation()
            guard AXUIElementSetAttributeValue(node, kAXValueAttribute as CFString, wanted) == .success,
                let result = current() as? NSNumber
            else { return false }
            return abs(result.doubleValue - number) < 0.01
        }
        try Task.checkCancellation()
        guard AXUIElementSetAttributeValue(node, kAXValueAttribute as CFString, text as CFString) == .success else {
            return false
        }
        return current() as? String == text
    }

    private func focus(_ node: AXUIElement) async throws -> Bool {
        guard let pid = index?.pid else { return false }
        return try await Self.inBackground {
            func isFocused() -> Bool { PilotAXIndex.focusedHandle(pid: pid).map { CFEqual($0, node) } ?? false }
            if isFocused() { return true }
            try Task.checkCancellation()
            AXUIElementSetAttributeValue(node, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            return isFocused()
        }
    }

    private func handle(_ id: Int) throws -> PilotAXIndex.Handle {
        guard AXIsProcessTrusted() else { throw PilotError.missingPermission("Accessibility") }
        guard let handle = index?.handles[id] else { throw PilotError.elementNotFound(id) }
        return handle
    }

    /// Center of the element's visible part, shifted by however far it moved since the observation.
    private func clickPoint(_ id: Int, handle: PilotAXIndex.Handle) async throws -> CGPoint {
        guard let index, let element = index.elements[id] else { throw PilotError.elementNotFound(id) }
        let live = await Task.detached(priority: .userInitiated) { AXSnapshot.frame(handle.node) }.value
        guard let live else { throw PilotError.elementNotFound(id) }
        let center = index.space.toScreen(CGPoint(x: element.frame.midX, y: element.frame.midY))
        return CGPoint(
            x: center.x + live.minX - handle.frame.minX, y: center.y + live.minY - handle.frame.minY)
    }

    /// Batched actions run against an older observation, so this repeats the policy check on what is there now and
    /// refuses anything that would need an approval the user was never asked for.
    private func check(_ action: PilotAction) async throws -> PilotSpace {
        let approved = inspected
        inspected = nil
        guard AXIsProcessTrusted() else { throw PilotError.missingPermission("Accessibility") }
        guard let app = targetApp() else { throw PilotError.invalidAction("no app is in focus") }
        switch action {
        case .type, .key: break
        default:
            guard let index else { throw PilotError.invalidAction("observe the screen before acting") }
            guard app.processIdentifier == index.pid else {
                throw PilotError.invalidAction("the front app changed. Look again before pointing at it")
            }
        }

        let live = await liveObservation(for: action)
        try Task.checkCancellation()
        let verdict = PilotPolicy.verdict(for: action, in: live)
        switch verdict {
        case .allow: return live.space
        case .block(let reason): throw PilotError.blocked(reason)
        case .confirm(let reason):
            guard let approved, approved.action == action, approved.verdict == verdict else {
                throw PilotError.blocked("\(reason) needs approval. Look again, then retry.")
            }
            return live.space
        }
    }

    private func liveObservation(for action: PilotAction) async -> PilotObservation {
        var live =
            lastObservation ?? PilotObservation(appName: "", bundleID: "", windowTitle: "", tree: "", elements: [:])
        guard let front = targetApp() else { return live }
        var target = Owner(
            pid: front.processIdentifier, name: front.localizedName ?? "", bundleID: front.bundleIdentifier ?? "")
        let space = live.space
        let frontPID = target.pid

        var id: Int?
        var points: [CGPoint] = []
        var typesText = false
        var pressesReturn = false
        switch action {
        case .press(let element), .setValue(let element, _): id = element
        case .click(let point, _, _): points = [point]
        case .drag(let from, let to): points = [from, to]
        case .scroll(let point?, _, _): points = [point]
        case .type(let text):
            target = openPrompt() ?? target
            typesText = true
            pressesReturn = text.contains(where: \.isNewline)
        case .key(let keys):
            target = openPrompt() ?? target
            let combo = try? PilotKeyCombo(keys)
            pressesReturn = combo?.key == "return"
            typesText =
                pressesReturn
                || combo.map { $0.key.count == 1 && (!$0.flags.contains(.maskCommand) || $0.key == "v") } ?? false
        default: break
        }
        var keyboardPID = frontPID
        switch action {
        case .type, .key:
            let found = await Task.detached(priority: .userInitiated) { PilotAXIndex.keyboardPID() }.value
            guard let found, found != frontPID else { break }
            keyboardPID = found
            let app = NSRunningApplication(processIdentifier: found)
            if !target.isBlocked {
                target = Owner(pid: found, name: app?.localizedName ?? "", bundleID: app?.bundleIdentifier ?? "")
            }
        default: break
        }

        var hits: [PilotElement] = []
        for point in points {
            let found = await hit(at: space.toScreen(point), space: space)
            hits = found.elements
            if !target.isBlocked, let owner = found.owner { target = owner }
        }

        let elementID = id
        let handle = elementID.flatMap { index?.handles[$0]?.node }
        let needsTerminalCheck =
            switch action {
            case .type, .key, .setValue: true
            default: false
            }
        let matchesNames = !PilotPolicy.isBrowser(bundleID: target.bundleID, name: target.name)
        let titlePID = target.pid
        let (retries, findsDefaultButton, focusPID) = (typesText, pressesReturn, keyboardPID)
        let probe = await Task.detached(priority: .userInitiated) {
            let focused = await PilotAXIndex.focused(pid: focusPID, space: space, retries: retries)
            let typed = needsTerminalCheck ? handle ?? focused?.handle : nil
            return (
                title: PilotAXIndex.windowTitle(pid: titlePID),
                focused: focused?.element,
                element: handle.flatMap { node in
                    elementID.flatMap { PilotAXIndex.describe(node, id: $0, space: space) }
                },
                defaultButton: findsDefaultButton
                    ? PilotAXIndex.defaultButton(pid: focusPID, focused: focused?.handle, space: space) : nil,
                isTerminal: typed.map { PilotAXIndex.isInTerminal($0, matchesNames: matchesNames) } ?? false
            )
        }.value

        live.appName = target.name
        live.bundleID = target.bundleID
        live.windowTitle = probe.title
        live.focusedElement = probe.focused
        for hit in hits { live.elements[hit.id] = hit }
        if let element = probe.element {
            let known = live.elements[element.id]
            live.elements[element.id] = PilotElement(
                id: element.id, role: element.role, label: element.label.isEmpty ? known?.label ?? "" : element.label,
                frame: element.frame, isSecure: element.isSecure)
        }
        live.elements[PilotAXIndex.defaultButtonID] = probe.defaultButton
        if probe.isTerminal {
            live.elements[PilotAXIndex.terminalID] = PilotElement(
                id: PilotAXIndex.terminalID, role: "AXGroup", label: "Terminal", frame: .zero)
        }
        return live
    }

    /// What a pointer event at a screen point reaches. The owner is nil for floating system UI such as the Dock, menu
    /// extras and notifications, which the front app's rules cover together with the returned elements.
    private func hit(at point: CGPoint, space: PilotSpace) async -> (owner: Owner?, elements: [PilotElement]) {
        let windows = Self.windows().filter { $0.frame.contains(point) }
        let below = owner(at: point, in: windows)
        if let below, below.isBlocked { return (below, []) }
        let fallbackPID = below?.pid ?? targetApp()?.processIdentifier
        let found = await Task.detached(priority: .userInitiated) {
            PilotAXIndex.hitTest(at: point, space: space)
                ?? fallbackPID.flatMap { PilotAXIndex.hitTest(pid: $0, at: point, space: space) }
        }.value
        guard let found else { return (below, []) }

        let app = NSRunningApplication(processIdentifier: found.pid)
        let layers = windows.filter { $0.pid == found.pid }.map(\.layer)
        let reached = Owner(pid: found.pid, name: app?.localizedName ?? "", bundleID: app?.bundleIdentifier ?? "")
        if reached.isBlocked || layers.contains(0) { return (reached, found.elements) }
        // Safari pages and open panels report a helper process without windows, so the window below names the app.
        return (layers.isEmpty ? below : nil, found.elements)
    }

    private func owner(at point: CGPoint, in windows: [ScreenWindow]) -> Owner? {
        let ownPID = getpid()
        let screenHeight = CGDisplayBounds(CGMainDisplayID()).height
        let flipped = CGPoint(x: point.x, y: screenHeight - point.y)
        let hitsOwnWindow = NSApplication.shared.windows.contains {
            $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(flipped)
        }
        if hitsOwnWindow { return Owner(pid: ownPID, name: "D-Shift", bundleID: "com.kylejeong2.dshift") }

        for window in windows where window.pid != ownPID {
            let owner = Self.owner(of: window)
            if window.layer == 0 || owner.isBlocked { return owner }
        }
        return nil
    }

    private func guardOwner(at point: CGPoint) async throws {
        guard let owner = await hit(at: point, space: PilotSpace()).owner, owner.isBlocked else { return }
        throw PilotError.blocked("Pilot never operates \(owner.name).")
    }

    private func openPrompt() -> Owner? {
        Self.windows().first { PilotPolicy.isSystemPrompt(bundleID: "", name: $0.owner) }
            .map { Self.owner(of: $0) }
    }

    private static func owner(of window: ScreenWindow) -> Owner {
        let app = NSRunningApplication(processIdentifier: window.pid)
        return Owner(pid: window.pid, name: app?.localizedName ?? window.owner, bundleID: app?.bundleIdentifier ?? "")
    }

    private static func windows() -> [ScreenWindow] {
        let list =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                let owner = window[kCGWindowOwnerName as String] as? String,
                let layer = window[kCGWindowLayer as String] as? Int,
                (window[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            return ScreenWindow(pid: pid, owner: owner, layer: layer, frame: frame)
        }
    }

    /// The frontmost app, or the app right behind D-Shift while its own window is active.
    private func targetApp() -> NSRunningApplication? {
        let ownPID = getpid()
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID { return front }
        return Self.windows().first { $0.layer == 0 && $0.pid != ownPID }
            .flatMap { NSRunningApplication(processIdentifier: $0.pid) }
    }

    /// Posted keys go to whichever window has keyboard focus, including a nonactivating D-Shift panel.
    private func takeKeyboard() async throws {
        guard let app = targetApp() else { throw PilotError.invalidAction("no app is in focus") }
        func isReady() -> Bool {
            NSApplication.shared.keyWindow == nil
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
        }
        if isReady() { return }
        try Task.checkCancellation()
        app.activate()
        let deadline = ContinuousClock.now + .milliseconds(500)
        while !isReady() {
            guard ContinuousClock.now < deadline else {
                throw PilotError.blocked("D-Shift still has keyboard focus.")
            }
            try await Task.sleep(for: .milliseconds(8))
        }
    }

    private func openApp(_ name: String) async throws {
        guard !PilotPolicy.isBlocked(bundleID: name, name: name) else {
            throw PilotError.blocked("Pilot never opens \(name).")
        }
        let found = await Task.detached(priority: .userInitiated) { Self.applicationURL(for: name) }.value
        guard let url = found else { throw PilotError.invalidAction("no app named \"\(name)\" was found") }
        let bundleID = Bundle(url: url)?.bundleIdentifier ?? ""
        guard !PilotPolicy.isBlocked(bundleID: bundleID, name: url.lastPathComponent) else {
            throw PilotError.blocked("Pilot never opens \(name).")
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        try Task.checkCancellation()
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        let deadline = ContinuousClock.now + .seconds(2)
        while NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier,
            ContinuousClock.now < deadline
        {
            try await Task.sleep(for: .milliseconds(8))
        }
    }

    private nonisolated static func applicationURL(for name: String) -> URL? {
        if name.contains("."), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) { return url }
        let last = URL(fileURLWithPath: name).lastPathComponent.lowercased()
        let wanted = last.hasSuffix(".app") ? String(last.dropLast(4)) : last
        let running = NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && $0.localizedName?.lowercased() == wanted
        }
        if let url = running?.bundleURL { return url }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = [
            "/Applications", "/System/Applications", "/Applications/Utilities", "/System/Applications/Utilities",
            "\(home)/Applications", "/System/Library/CoreServices",
        ]
        let apps = folders.flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)) ?? []
        }.filter { $0.pathExtension == "app" }
        func title(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent.lowercased() }
        if let exact = apps.first(where: { title($0) == wanted }) { return exact }
        return apps.filter { title($0).split(separator: " ").contains(Substring(wanted)) }
            .min { title($0).count < title($1).count }
    }
}
