import AppKit
import ApplicationServices

struct ScreenContext: Equatable {
    let appName: String
    let windowTitle: String
    let tree: String
    /// Focused window in global screen points, top-left origin (the accessibility coordinate space).
    var windowFrame: CGRect? = nil
}

/// Serializes the focused window's accessibility tree into compact indented text for the model.
enum AXSnapshot {
    private static let maxNodesVisited = 3000
    private static let maxOutputChars = 60_000
    private static let maxValueChars = 500
    private static let maxDepth = 40
    /// Position of `kAXValueAttribute` in the attribute lists below.
    private static let valueIndex = 2
    /// Far beyond any display. Apps report their own frames, and converting a huge or NaN one to Int would crash.
    private static let maxCoordinate: CGFloat = 1_000_000
    /// Busy Electron apps can answer each attribute read slowly, so the whole walk gets a time budget.
    private static let timeBudget: TimeInterval = 1.5
    private static let structuralRoles: Set<String> = [
        "AXGroup", "AXUnknown", "AXSplitGroup", "AXScrollArea", "AXLayoutArea",
    ]
    private static let baseAttributes: CFArray =
        [
            kAXRoleAttribute,
            kAXTitleAttribute,
            kAXValueAttribute,
            kAXDescriptionAttribute,
            kAXPlaceholderValueAttribute,
            kAXChildrenAttribute,
            kAXSubroleAttribute,
        ] as CFArray
    private static let frameAttributes: CFArray =
        [
            kAXRoleAttribute,
            kAXTitleAttribute,
            kAXValueAttribute,
            kAXDescriptionAttribute,
            kAXPlaceholderValueAttribute,
            kAXChildrenAttribute,
            kAXPositionAttribute,
            kAXSizeAttribute,
            kAXSubroleAttribute,
        ] as CFArray
    private static let geometryAttributes: CFArray =
        [
            kAXPositionAttribute,
            kAXSizeAttribute,
        ] as CFArray

    struct NodeAttributes {
        let role: String
        let texts: [String]
        let children: [AXUIElement]
        let frame: CGRect?
    }

    /// `includeFrames` appends each element's `[x,y wxh]` in global screen points, for drawing over it.
    static func capture(app: NSRunningApplication, includeFrames: Bool = false) -> ScreenContext {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.5)
        // Chrome and Electron only build their full tree once an assistive client asks for it.
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        let appName = app.localizedName ?? app.bundleIdentifier ?? "Unknown app"
        guard let window = element(appElement, kAXFocusedWindowAttribute) ?? element(appElement, kAXMainWindowAttribute)
        else {
            return ScreenContext(appName: appName, windowTitle: "", tree: "(no accessible window)")
        }

        var walker = Walker(focused: element(appElement, kAXFocusedUIElementAttribute), includeFrames: includeFrames)
        walker.walk(window, depth: 0)

        var tree = walker.lines.joined(separator: "\n")
        if walker.truncated { tree += "\n(truncated)" }
        if let focused = walker.focused, string(focused, kAXSubroleAttribute) != kAXSecureTextFieldSubrole,
            let selection = string(focused, kAXSelectedTextAttribute), !selection.isEmpty
        {
            tree += "\n\nSelected text:\n\(selection.prefix(maxValueChars * 4))"
        }
        return ScreenContext(
            appName: appName, windowTitle: string(window, kAXTitleAttribute) ?? "", tree: tree,
            windowFrame: frame(window)
        )
    }

    private struct Walker {
        let focused: AXUIElement?
        let includeFrames: Bool
        var lines: [String] = []
        var visited = 0
        var outputChars = 0
        var truncated = false
        let deadline = ContinuousClock.now + .seconds(timeBudget)

        mutating func walk(_ node: AXUIElement, depth: Int) {
            guard visited < maxNodesVisited, outputChars < maxOutputChars, depth < maxDepth,
                ContinuousClock.now < deadline
            else {
                truncated = true
                return
            }
            visited += 1

            let attrs = nodeAttributes(node, includeFrames: includeFrames)
            let isFocused = focused.map { CFEqual($0, node) } ?? false

            var childDepth = depth
            if let line = formatLine(
                role: attrs.role,
                texts: attrs.texts,
                depth: depth,
                frame: attrs.frame,
                includeFrames: includeFrames,
                isFocused: isFocused
            ) {
                lines.append(line)
                outputChars += line.count
                childDepth += 1
            }

            for child in attrs.children {
                walk(child, depth: childDepth)
            }
        }
    }

    private static func value(_ node: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(node, attribute as CFString, &result) == .success ? result : nil
    }

    private static func isAXError(_ value: AnyObject) -> Bool {
        CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetType(value as! AXValue) == .axError
    }

    private static func nodeAttributes(_ node: AXUIElement, includeFrames: Bool) -> NodeAttributes {
        let attributes = includeFrames ? frameAttributes : baseAttributes
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(node, attributes, [], &values) == .success,
            let rawValues = values
        else {
            return NodeAttributes(role: "AXUnknown", texts: [], children: [], frame: nil)
        }
        return parseNodeAttributes(rawValues as [AnyObject], includeFrames: includeFrames)
    }

    static func parseNodeAttributes(_ values: [AnyObject], includeFrames: Bool) -> NodeAttributes {
        func stringValue(at index: Int) -> String? {
            guard index < values.count, !isAXError(values[index]) else { return nil }
            return values[index] as? String
        }

        let role = stringValue(at: 0) ?? "AXUnknown"
        var texts: [String] = []
        texts.reserveCapacity(4)
        // Apps are supposed to mask password fields themselves, but not all do.
        let isSecure = stringValue(at: includeFrames ? 8 : 6) == kAXSecureTextFieldSubrole
        for index in 1...4 where !(isSecure && index == valueIndex) {
            if let raw = stringValue(at: index) {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    texts.append(trimmed)
                }
            }
        }

        let children: [AXUIElement] =
            if values.count > 5, !isAXError(values[5]) {
                values[5] as? [AXUIElement] ?? []
            } else {
                []
            }

        let frame: CGRect? =
            if includeFrames, values.count > 7 {
                parseFrame(position: values[6], size: values[7])
            } else {
                nil
            }

        return NodeAttributes(role: role, texts: texts, children: children, frame: frame)
    }

    static func deduplicateTexts(_ texts: [String]) -> [String] {
        var unique: [String] = []
        unique.reserveCapacity(texts.count)
        for text in texts where !unique.contains(text) {
            unique.append(text)
        }
        return unique
    }

    /// Web views clamp scrolled-out elements to a 1pt sliver at the viewport edge, so those are marked offscreen.
    static func formatFrame(_ frame: CGRect?) -> String {
        guard let frame else { return "" }
        if frame.width <= 1 || frame.height <= 1 { return " [offscreen]" }
        return " [\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))]"
    }

    static func formatLine(
        role: String,
        texts: [String],
        depth: Int,
        frame: CGRect? = nil,
        includeFrames: Bool = false,
        isFocused: Bool = false
    ) -> String? {
        let isEmptyContainer = texts.isEmpty && structuralRoles.contains(role) && !isFocused
        if isEmptyContainer { return nil }

        let label = deduplicateTexts(texts)
            .map { "\"\($0.prefix(maxValueChars).replacingOccurrences(of: "\n", with: " "))\"" }
            .joined(separator: " ")
        return String(repeating: "  ", count: depth)
            + role.replacingOccurrences(of: "AX", with: "")
            + (label.isEmpty ? "" : " \(label)")
            + (includeFrames ? formatFrame(frame) : "")
            + (isFocused ? "  <- FOCUSED" : "")
    }

    static func parseFrame(position: AnyObject, size: AnyObject) -> CGRect? {
        guard CFGetTypeID(position) == AXValueGetTypeID(),
            CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
            AXValueGetValue(size as! AXValue, .cgSize, &extent),
            extent.width > 0, extent.height > 0,
            [origin.x, origin.y, extent.width, extent.height].allSatisfy({ abs($0) < maxCoordinate })
        else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    static func frame(_ node: AXUIElement) -> CGRect? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(node, geometryAttributes, [], &values) == .success,
            let rawValues = values
        else { return nil }
        let items = rawValues as [AnyObject]
        guard items.count >= 2 else { return nil }
        return parseFrame(position: items[0], size: items[1])
    }

    static func string(_ node: AXUIElement, _ attribute: String) -> String? {
        value(node, attribute) as? String
    }

    static func element(_ node: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let result = value(node, attribute), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }
}
