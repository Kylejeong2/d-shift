import AppKit
import ApplicationServices

struct PilotAXIndex {
    struct Node: Equatable {
        var role = "AXUnknown"
        var subrole = ""
        var title = ""
        var value = ""
        var detail = ""
        var placeholder = ""
        var help = ""
        var isOn: Bool?
        var isEnabled = true
        var isSelected = false
        var frame: CGRect?

        var isSecure: Bool { subrole == "AXSecureTextField" }

        var label: String {
            if subrole == "AXTrashDockItem" { return "Trash" }
            let names = AXSnapshot.deduplicateTexts([title, detail].filter { !$0.isEmpty }).joined(separator: ", ")
            if !names.isEmpty { return names }
            if PilotAXIndex.readingRoles.contains(role), !value.isEmpty { return value }
            if !placeholder.isEmpty { return placeholder }
            return help.isEmpty ? PilotAXIndex.windowButtonLabels[subrole] ?? "" : help
        }

        var isListed: Bool {
            if PilotAXIndex.unlistedRoles.contains(role) { return false }
            return PilotAXIndex.controlRoles.contains(role) || PilotAXIndex.entryRoles.contains(role)
                || !label.isEmpty || !value.isEmpty
        }
    }

    struct Handle {
        let node: AXUIElement
        let frame: CGRect
    }

    static let controlRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXLink", "AXMenuItem",
        "AXMenuBarItem", "AXDisclosureTriangle", "AXIncrementor", "AXColorWell", "AXSwitch", "AXDockItem",
    ]
    static let entryRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXDateField", "AXDateTimeArea", "AXTimeField",
        "AXSlider",
    ]
    static let maxNodes = 1500
    static let maxCharacters = 24_000
    static let hitIDs = -99...(-1)
    static let defaultButtonID = -100
    static let terminalID = -101

    fileprivate static let windowButtonLabels = [
        "AXCloseButton": "Close", "AXMinimizeButton": "Minimize", "AXZoomButton": "Zoom",
        "AXFullScreenButton": "Full screen",
    ]
    fileprivate static let readingRoles: Set<String> = ["AXStaticText", "AXHeading"]
    fileprivate static let unlistedRoles: Set<String> = [
        "AXWindow", "AXMenuBar", "AXMenu", "AXScrollBar", "AXValueIndicator", "AXSplitter", "AXColumn",
    ]
    private static let toggleRoles: Set<String> = ["AXCheckBox", "AXRadioButton", "AXSwitch"]
    private static let overlayRoles: Set<String> = ["AXMenu", "AXSheet", "AXPopover"]
    private static let clippingRoles: Set<String> = ["AXScrollArea", "AXWebArea"]
    private static let timeBudget = Duration.milliseconds(250)
    private static let messagingTimeout: Float = 0.25
    private static let maxDepth = 60
    private static let maxLabel = 300
    private static let maxValue = 500
    private static let attributes =
        [
            kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute,
            kAXPlaceholderValueAttribute, kAXHelpAttribute, kAXEnabledAttribute, kAXSelectedAttribute,
            kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
        ] as CFArray
    private static let terminalAttributes =
        [
            kAXRoleAttribute, kAXRoleDescriptionAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
            "AXDOMClassList", kAXParentAttribute,
        ] as CFArray
    private static let terminalClasses: Set<String> = ["hterm", "jp-terminal", "lm-terminal"]
    private static let maxTerminalDepth = 8

    let pid: pid_t
    let appName: String
    let bundleID: String
    let windowTitle: String
    let windowFrame: CGRect?
    let displayID: CGDirectDisplayID
    let space: PilotSpace
    let tree: String
    let elements: [Int: PilotElement]
    let handles: [Int: Handle]
    let focusedElement: PilotElement?

    static func capture(app: NSRunningApplication) -> PilotAXIndex {
        let root = application(app.processIdentifier)
        // Chrome and Electron only build their full tree once an assistive client asks for it.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        let focused = AXSnapshot.element(root, kAXFocusedUIElementAttribute)
        let window =
            AXSnapshot.element(root, kAXFocusedWindowAttribute) ?? AXSnapshot.element(root, kAXMainWindowAttribute)
        let windowFrame = window.flatMap(AXSnapshot.frame)
        let displayID = windowFrame.map(PilotScreenFeed.display) ?? CGMainDisplayID()
        let screen = CGDisplayBounds(displayID)
        let space = PilotScreenFeed.space(for: screen)

        var walker = Walker(focused: focused, space: space, screen: screen)
        if let menu = focused.flatMap(openMenu) { walker.walk(menu, clip: screen) }
        if let menuBar = AXSnapshot.element(root, kAXMenuBarAttribute) { walker.walk(menuBar, clip: screen) }
        if let window {
            for child in read(window).children where AXSnapshot.string(child, kAXRoleAttribute) == "AXSheet" {
                walker.walk(child, clip: screen)
            }
            walker.walk(window, clip: screen)
        } else {
            walker.lines.append("(no accessible window)")
        }
        walker.addFocusedIfMissing()
        if walker.isTruncated { walker.lines.append("(truncated)") }

        return PilotAXIndex(
            pid: app.processIdentifier,
            appName: app.localizedName ?? app.bundleIdentifier ?? "Unknown app",
            bundleID: app.bundleIdentifier ?? "",
            windowTitle: window.flatMap { AXSnapshot.string($0, kAXTitleAttribute) } ?? "",
            windowFrame: windowFrame, displayID: displayID, space: space,
            tree: walker.lines.joined(separator: "\n"), elements: walker.elements, handles: walker.handles,
            focusedElement: walker.focusedID.flatMap { walker.elements[$0] })
    }

    static func focusedHandle(pid: pid_t) -> AXUIElement? {
        AXSnapshot.element(application(pid), kAXFocusedUIElementAttribute)
    }

    static func windowTitle(pid: pid_t) -> String {
        AXSnapshot.element(application(pid), kAXFocusedWindowAttribute)
            .flatMap { AXSnapshot.string($0, kAXTitleAttribute) } ?? ""
    }

    /// Nil when the app did not answer, so a failed read never looks like an ordinary element.
    static func describe(_ handle: AXUIElement, id: Int, space: PilotSpace) -> PilotElement? {
        guard let values = attributeValues(of: handle), values.first is String else { return nil }
        let node = parse(values).node
        return element(id: id, node: node, label: node.label, frame: node.frame ?? .zero, space: space)
    }

    static func focused(
        pid: pid_t, space: PilotSpace, retries: Bool
    ) async -> (handle: AXUIElement, element: PilotElement)? {
        func current() -> (handle: AXUIElement, element: PilotElement)? {
            guard let handle = focusedHandle(pid: pid), var element = describe(handle, id: 0, space: space) else {
                return nil
            }
            var isEditable = DarwinBoolean(false)
            AXUIElementIsAttributeSettable(handle, kAXSelectedTextRangeAttribute as CFString, &isEditable)
            element.isEditable = isEditable.boolValue
            return (handle, element)
        }
        if let found = current() { return found }
        guard retries else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(500)
        while ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
            if let found = current() { return found }
        }
        return nil
    }

    /// The app that receives keys, which differs from the front app while a floating panel such as Spotlight is open.
    static func keyboardPID() -> pid_t? {
        let root = AXUIElementCreateSystemWide()
        // A timeout on the system-wide element applies to the whole process, so it is reset right after the call.
        AXUIElementSetMessagingTimeout(root, messagingTimeout)
        defer { AXUIElementSetMessagingTimeout(root, 0) }
        var pid: pid_t = 0
        guard let app = AXSnapshot.element(root, kAXFocusedApplicationAttribute),
            AXUIElementGetPid(app, &pid) == .success, pid != getpid()
        else { return nil }
        return pid
    }

    static func defaultButton(pid: pid_t, focused: AXUIElement?, space: PilotSpace) -> PilotElement? {
        let windows = [
            focused.flatMap { AXSnapshot.element($0, "AXTopLevelUIElement") },
            AXSnapshot.element(application(pid), kAXFocusedWindowAttribute),
        ]
        for case let window? in windows {
            AXUIElementSetMessagingTimeout(window, messagingTimeout)
            guard let button = AXSnapshot.element(window, kAXDefaultButtonAttribute) else { continue }
            return describe(button, id: defaultButtonID, space: space)
        }
        return nil
    }

    /// The element under a screen point followed by the controls that contain it, with ids from `hitIDs`.
    /// Without a pid it asks the whole system, so it also sees the Dock, menu extras and notifications.
    static func hitTest(
        pid: pid_t? = nil, at point: CGPoint, space: PilotSpace
    ) -> (pid: pid_t, elements: [PilotElement])? {
        let root = pid.map(application) ?? AXUIElementCreateSystemWide()
        // A timeout on the system-wide element applies to the whole process, so it is reset right after the call.
        if pid == nil { AXUIElementSetMessagingTimeout(root, messagingTimeout) }
        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &hit)
        if pid == nil { AXUIElementSetMessagingTimeout(root, 0) }

        var owner: pid_t = 0
        guard result == .success, var current = hit, AXUIElementGetPid(current, &owner) == .success,
            owner != getpid()
        else { return nil }
        guard let target = describe(current, id: hitIDs.upperBound, space: space) else { return (owner, []) }
        var found = [target]
        for _ in 0..<5 {
            guard let parent = AXSnapshot.element(current, kAXParentAttribute),
                let element = describe(parent, id: hitIDs.upperBound - found.count, space: space)
            else { break }
            if controlRoles.contains(element.role) { found.append(element) }
            current = parent
        }
        return (owner, found)
    }

    /// Whether the element or a close ancestor is a terminal built into another app.
    /// Web pages use "Terminal" as an ordinary label, so browsers pass `matchesNames: false`.
    static func isInTerminal(_ handle: AXUIElement, matchesNames: Bool) -> Bool {
        var current = handle
        for _ in 0..<maxTerminalDepth {
            AXUIElementSetMessagingTimeout(current, messagingTimeout)
            var result: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(current, terminalAttributes, [], &result) == .success,
                let result
            else { return false }
            let values = result as [AnyObject]
            guard values.count >= 6, !["AXWindow", "AXApplication"].contains(values[0] as? String) else { return false }
            let names = matchesNames ? [values[2], values[3]].compactMap { $0 as? String } : []
            if isTerminal(
                roleDescription: values[1] as? String ?? "", names: names, classes: values[4] as? [String] ?? [])
            {
                return true
            }
            guard CFGetTypeID(values[5]) == AXUIElementGetTypeID() else { return false }
            current = values[5] as! AXUIElement
        }
        return false
    }

    static func isTerminal(roleDescription: String, names: [String], classes: [String]) -> Bool {
        if roleDescription.lowercased().contains("terminal") { return true }
        let isNamed = names.contains { name in
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return name.wholeMatch(of: #/terminal( \d+)?(,.*)?/#) != nil
        }
        return isNamed
            || classes.contains { $0.lowercased().hasPrefix("xterm") || terminalClasses.contains($0.lowercased()) }
    }

    static func parse(_ values: [AnyObject]) -> (node: Node, children: [AXUIElement]) {
        guard values.count >= 12 else { return (Node(), []) }
        func text(_ index: Int) -> String {
            (values[index] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        var node = Node()
        node.role = values[0] as? String ?? "AXUnknown"
        node.subrole = text(1)
        node.title = text(2)
        node.detail = text(4)
        node.placeholder = text(5)
        node.help = text(6)
        if !node.isSecure {
            node.value = text(3)
            if toggleRoles.contains(node.role) { node.isOn = (values[3] as? NSNumber).map { $0.intValue != 0 } }
        }
        node.isEnabled = values[7] as? Bool ?? true
        node.isSelected = values[8] as? Bool ?? false
        node.frame = AXSnapshot.parseFrame(position: values[9], size: values[10])
        return (node, values[11] as? [AXUIElement] ?? [])
    }

    /// The part of an element that can be seen and clicked, or nil when it is clipped away or collapsed to a sliver.
    static func visibleFrame(_ frame: CGRect, in clip: CGRect) -> CGRect? {
        let visible = frame.intersection(clip)
        return visible.width > 1 && visible.height > 1 ? visible : nil
    }

    static func line(for element: PilotElement, node: Node, isFocused: Bool) -> String {
        var line = "\(element.id) \(element.role.replacingOccurrences(of: "AX", with: ""))"
        if !element.label.isEmpty { line += " \(quoted(element.label, limit: maxLabel))" }
        if element.isSecure {
            line += " secure"
        } else if !node.value.isEmpty, node.value != node.label {
            line += " = \(quoted(node.value, limit: maxValue))"
        }
        if let isOn = node.isOn { line += isOn ? " on" : " off" }
        if !node.isEnabled { line += " disabled" }
        line += AXSnapshot.formatFrame(element.frame)
        return isFocused ? line + " FOCUSED" : line
    }

    private static func quoted(_ text: String, limit: Int) -> String {
        "\"\(text.prefix(limit).split(whereSeparator: \.isNewline).joined(separator: " "))\""
    }

    private static func element(
        id: Int, node: Node, label: String, frame: CGRect, space: PilotSpace
    ) -> PilotElement {
        PilotElement(
            id: id, role: node.role, label: String(label.prefix(maxLabel)), frame: space.toModel(frame),
            isSecure: node.isSecure)
    }

    private static func application(_ pid: pid_t) -> AXUIElement {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, messagingTimeout)
        return root
    }

    private static func read(_ handle: AXUIElement) -> (node: Node, children: [AXUIElement]) {
        parse(attributeValues(of: handle) ?? [])
    }

    private static func attributeValues(of handle: AXUIElement) -> [AnyObject]? {
        AXUIElementSetMessagingTimeout(handle, messagingTimeout)
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(handle, attributes, [], &values) == .success, let values else {
            return nil
        }
        return values as [AnyObject]
    }

    private static func openMenu(from focused: AXUIElement) -> AXUIElement? {
        if let shown = AXSnapshot.element(focused, "AXShownMenuUIElement") { return shown }
        var menu: AXUIElement?
        var current = focused
        for _ in 0..<12 {
            let role = AXSnapshot.string(current, kAXRoleAttribute)
            if role == "AXMenu" { menu = current } else if role != "AXMenuItem" { break }
            guard let parent = AXSnapshot.element(current, kAXParentAttribute) else { break }
            current = parent
        }
        return menu
    }

    private static func visibleItems(of handle: AXUIElement, role: String) -> [AXUIElement]? {
        let names: [String]
        switch role {
        case "AXTable", "AXOutline": names = [kAXHeaderAttribute, kAXVisibleRowsAttribute]
        case "AXList": names = [kAXVisibleChildrenAttribute]
        default: return nil
        }
        var items: [AXUIElement] = []
        for name in names {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(handle, name as CFString, &value) == .success, let value else {
                continue
            }
            if CFGetTypeID(value) == AXUIElementGetTypeID() {
                items.append(value as! AXUIElement)
            } else if let list = value as? [AXUIElement], !list.isEmpty {
                items += list
            } else {
                return nil
            }
        }
        return items.isEmpty ? nil : items
    }

    private struct Walker {
        let focused: AXUIElement?
        let space: PilotSpace
        let screen: CGRect
        let deadline = ContinuousClock.now + timeBudget
        var lines: [String] = []
        var elements: [Int: PilotElement] = [:]
        var handles: [Int: Handle] = [:]
        var focusedID: Int?
        var isTruncated = false
        private var visited = 0
        private var characters = 0
        private var overlays: [AXUIElement] = []

        init(focused: AXUIElement?, space: PilotSpace, screen: CGRect) {
            self.focused = focused
            self.space = space
            self.screen = screen
        }

        mutating func walk(_ handle: AXUIElement, clip: CGRect, depth: Int = 0, parentLabel: String = "") {
            guard visited < maxNodes, characters < maxCharacters, depth < maxDepth, ContinuousClock.now < deadline
            else {
                isTruncated = true
                return
            }
            visited += 1
            let (node, children) = PilotAXIndex.read(handle)
            var clip = clip
            if overlayRoles.contains(node.role) {
                if overlays.contains(where: { CFEqual($0, handle) }) { return }
                overlays.append(handle)
                clip = screen
            }

            let isFocused = focused.map { CFEqual($0, handle) } ?? false
            var id: Int?
            if let frame = node.frame {
                if let visible = PilotAXIndex.visibleFrame(frame, in: clip) {
                    let repeatsParent = node.role == "AXStaticText" && node.label == parentLabel
                    if isFocused || (node.isListed && !repeatsParent) {
                        id = add(handle, node: node, frame: frame, visible: visible, isFocused: isFocused)
                    }
                    if clippingRoles.contains(node.role) || node.role == "AXWindow" { clip = visible }
                } else if frame.width > 1, frame.height > 1 {
                    return
                }
            }
            if node.isSecure || (node.role == "AXMenuBarItem" && !node.isSelected) { return }

            let label = node.label.isEmpty ? parentLabel : node.label
            for child in PilotAXIndex.visibleItems(of: handle, role: node.role) ?? children {
                walk(child, clip: clip, depth: depth + 1, parentLabel: label)
            }
            if let id, node.label.isEmpty, controlRoles.contains(node.role) {
                adoptChildLabels(id, node: node, isFocused: isFocused)
            }
        }

        mutating func addFocusedIfMissing() {
            guard focusedID == nil, let focused else { return }
            let node = PilotAXIndex.read(focused).node
            guard let frame = node.frame, node.role != "AXWindow" else { return }
            let visible = PilotAXIndex.visibleFrame(frame, in: screen) ?? frame
            _ = add(focused, node: node, frame: frame, visible: visible, isFocused: true)
        }

        private mutating func add(
            _ handle: AXUIElement, node: Node, frame: CGRect, visible: CGRect, isFocused: Bool
        ) -> Int {
            let id = elements.count + 1
            let element = PilotAXIndex.element(id: id, node: node, label: node.label, frame: visible, space: space)
            elements[id] = element
            handles[id] = Handle(node: handle, frame: frame)
            if isFocused { focusedID = id }
            lines.append(PilotAXIndex.line(for: element, node: node, isFocused: isFocused))
            characters += lines[lines.count - 1].count + 1
            return id
        }

        private mutating func adoptChildLabels(_ id: Int, node: Node, isFocused: Bool) {
            guard let element = elements[id], elements.count > id else { return }
            let label = (id + 1...elements.count).compactMap { elements[$0]?.label }.filter { !$0.isEmpty }
                .prefix(6).joined(separator: " ")
            guard !label.isEmpty else { return }
            let named = PilotElement(
                id: id, role: element.role, label: String(label.prefix(maxLabel)), frame: element.frame,
                isSecure: element.isSecure)
            elements[id] = named
            let line = PilotAXIndex.line(for: named, node: node, isFocused: isFocused)
            characters += line.count - lines[id - 1].count
            lines[id - 1] = line
        }
    }
}
