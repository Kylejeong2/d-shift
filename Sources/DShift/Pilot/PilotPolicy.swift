import CoreGraphics
import Foundation

enum PilotPolicy {
    private struct AppGroup {
        let names: Set<String>
        let bundlePrefixes: [String]

        func contains(bundleID: String, name: String) -> Bool {
            let id = bundleID.lowercased()
            return names.contains(PilotPolicy.normalized(name)) || bundlePrefixes.contains { id.hasPrefix($0) }
        }
    }

    private static let terminals = AppGroup(
        names: [
            "terminal", "iterm", "iterm2", "ghostty", "warp", "kitty", "alacritty", "wezterm", "wezterm-gui", "hyper",
            "script editor", "automator",
        ],
        bundlePrefixes: [
            "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.", "net.kovidgoyal.kitty",
            "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "org.wezfurlong.wezterm", "co.zeit.hyper",
            "com.apple.scripteditor2", "com.apple.automator",
        ])
    private static let passwordManagers = AppGroup(
        names: [
            "1password", "1password 7", "1password 8", "bitwarden", "dashlane", "lastpass", "keychain access",
            "passwords",
        ],
        bundlePrefixes: [
            "com.1password.", "com.agilebits.", "com.bitwarden.", "com.dashlane.", "com.lastpass.",
            "com.apple.keychainaccess", "com.apple.passwords",
        ])
    private static let ownApp = AppGroup(names: ["d-shift", "dshift"], bundlePrefixes: ["com.kylejeong2.dshift"])
    private static let systemPrompts = AppGroup(
        names: ["securityagent", "usernotificationcenter", "tccd", "coreauthd", "universalaccessauthwarn"],
        bundlePrefixes: [
            "com.apple.securityagent", "com.apple.usernotificationcenter", "com.apple.tccd",
            "com.apple.localauthentication", "com.apple.coreauthd", "com.apple.accessibility.universalaccessauthwarn",
            "com.apple.corelocationagent",
        ])
    private static let systemSettings = AppGroup(
        names: ["system settings", "system preferences"], bundlePrefixes: ["com.apple.systempreferences"])
    private static let mail = AppGroup(names: ["mail"], bundlePrefixes: ["com.apple.mail"])
    private static let messaging = AppGroup(
        names: [
            "messages", "mail", "slack", "discord", "whatsapp", "telegram", "microsoft teams", "teams", "signal",
            "microsoft outlook", "outlook",
        ],
        bundlePrefixes: [
            "com.apple.mobilesms", "com.apple.mail", "com.tinyspeck.slackmacgap", "com.hnc.discord",
            "net.whatsapp.", "ru.keepcoder.telegram", "com.tdesktop.telegram", "org.telegram.", "com.microsoft.teams",
            "org.whispersystems.signal", "com.microsoft.outlook",
        ])
    private static let browsers = AppGroup(
        names: ["safari", "google chrome", "firefox", "microsoft edge", "arc", "brave browser", "opera", "vivaldi"],
        bundlePrefixes: [
            "com.apple.safari", "com.google.chrome", "org.chromium.", "org.mozilla.", "com.microsoft.edgemac",
            "company.thebrowser.", "com.brave.browser", "com.vivaldi.", "com.operasoftware.", "com.kagi.",
            "ai.perplexity.comet", "com.openai.atlas", "app.zen-browser.",
        ])

    private static let privacyPanes = [
        "privacy", "security", "accessibility", "recording", "full disk access", "input monitoring", "automation",
        "files & folders", "files and folders", "developer tools", "app management", "passwords", "password", "camera",
        "microphone", "location services",
    ]
    private static let consequentialWords: Set<String> = [
        "send", "post", "publish", "submit", "delete", "erase", "trash", "remove", "empty", "buy", "pay", "purchase",
        "order", "checkout", "transfer", "confirm", "install", "unsubscribe", "share", "discard", "overwrite", "donate",
        "subscribe", "reset", "deploy", "merge",
    ]
    private static let maxPassiveWords = 5
    private static let keysAllowedInSecureFields: Set<String> = ["tab", "return", "escape", "left", "right"]

    static func verdict(for action: PilotAction, in observation: PilotObservation) -> PilotVerdict {
        switch action {
        case .look, .wait, .annotate, .clearAnnotations, .openURL: return .allow
        case .openApp(let name):
            guard let kind = blockedKind(bundleID: name, name: name) else { return .allow }
            return .block("Pilot never opens \(kind).")
        default: break
        }

        if let reason = blockReason(for: observation) { return .block(reason) }
        let app = observation.appName.isEmpty ? "this app" : observation.appName

        switch action {
        case .press(let id):
            guard let element = observation.elements[id] else { return .allow }
            return pointerVerdict([element], verb: "Press", app: app, observation: observation)
        case .click(let point, _, let rightButton):
            if rightButton { return .allow }
            return pointerVerdict(
                targets(at: point, in: observation), verb: "Click", app: app, observation: observation)
        case .drag(_, let end):
            return pointerVerdict(
                targets(at: end, in: observation), verb: "Drop onto", app: app, observation: observation)
        case .setValue(let id, _):
            return observation.elements[id]?.isSecure == true ? .block(secureReason) : .allow
        case .type(let text):
            if observation.focusedElement?.isSecure == true { return .block(secureReason) }
            let hasNewline = text.contains(where: \.isNewline)
            if hasNewline, let reason = returnReason(in: observation, app: app) {
                return .confirm("Type a new line in \(app), which may \(reason)")
            }
            if hasNewline || text.contains(" "), let focused = observation.focusedElement, isConsequential(focused) {
                return .confirm("Press \(name(of: focused)) in \(app)")
            }
            return .allow
        case .key(let keys):
            guard let combo = try? PilotKeyCombo(keys) else { return .allow }
            return keyVerdict(combo, app: app, observation: observation)
        case .scroll, .openApp, .openURL, .wait, .look, .annotate, .clearAnnotations:
            return .allow
        }
    }

    static func isBlocked(bundleID: String, name: String = "") -> Bool {
        blockedKind(bundleID: bundleID, name: name) != nil
    }

    static func isPrivate(bundleID: String, name: String = "") -> Bool {
        passwordManagers.contains(bundleID: bundleID, name: name)
    }

    static func isSystemPrompt(bundleID: String, name: String = "") -> Bool {
        systemPrompts.contains(bundleID: bundleID, name: name)
    }

    static func isConsequential(_ element: PilotElement) -> Bool {
        let role = "AX" + role(of: element)
        if PilotAXIndex.entryRoles.contains(role) { return false }
        let words = element.label.lowercased().split { !$0.isLetter }
        if !PilotAXIndex.controlRoles.contains(role), words.count > maxPassiveWords { return false }
        return words.contains { consequentialWords.contains(String($0)) }
            || zip(words, words.dropFirst()).contains { $0 == "sign" && $1 == "out" }
    }

    static func targets(at point: CGPoint, in observation: PilotObservation) -> [PilotElement] {
        let containing = observation.elements.values.filter { $0.frame.contains(point) }
            .sorted { ($0.frame.width * $0.frame.height, $1.id) < ($1.frame.width * $1.frame.height, $0.id) }
        guard let smallest = containing.first else { return [] }
        let control = containing.first { PilotAXIndex.controlRoles.contains("AX" + role(of: $0)) }
        return control == nil || control == smallest ? [smallest] : [smallest, control].compactMap { $0 }
    }

    private static let secureReason = "Pilot never types into password fields."

    private static func normalized(_ name: String) -> String {
        let last = name.split(separator: "/").last.map(String.init) ?? name
        let base = last.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return base.hasSuffix(".app") ? String(base.dropLast(4)) : base
    }

    private static func blockedKind(bundleID: String, name: String) -> String? {
        if terminals.contains(bundleID: bundleID, name: name) { return "terminal or scripting apps" }
        if passwordManagers.contains(bundleID: bundleID, name: name) { return "password managers" }
        if ownApp.contains(bundleID: bundleID, name: name) { return "D-Shift itself" }
        if systemPrompts.contains(bundleID: bundleID, name: name) { return "system permission prompts" }
        return nil
    }

    private static func blockReason(for observation: PilotObservation) -> String? {
        if let kind = blockedKind(bundleID: observation.bundleID, name: observation.appName) {
            return "Pilot never operates \(kind)."
        }
        if systemSettings.contains(bundleID: observation.bundleID, name: observation.appName),
            isPrivacyPane(observation.windowTitle)
        {
            return "Pilot never changes privacy and security settings."
        }
        return nil
    }

    private static func isPrivacyPane(_ title: String) -> Bool {
        let title = title.lowercased()
        return privacyPanes.contains { title.contains($0) }
    }

    private static func pointerVerdict(
        _ elements: [PilotElement], verb: String, app: String, observation: PilotObservation
    ) -> PilotVerdict {
        if systemSettings.contains(bundleID: observation.bundleID, name: observation.appName),
            elements.contains(where: { isPrivacyPane($0.label) })
        {
            return .block("Pilot never opens privacy and security settings.")
        }
        guard let element = elements.first(where: isConsequential) else { return .allow }
        return .confirm("\(verb) \(name(of: element)) in \(app)")
    }

    private static func keyVerdict(
        _ combo: PilotKeyCombo, app: String, observation: PilotObservation
    ) -> PilotVerdict {
        if observation.focusedElement?.isSecure == true, !keysAllowedInSecureFields.contains(combo.key) {
            return .block(secureReason)
        }
        let command = combo.flags.contains(.maskCommand)
        if command {
            switch combo.key {
            case "delete", "forwarddelete":
                let shift = combo.flags.contains(.maskShift)
                return .confirm("Press Command-\(shift ? "Shift-" : "")Delete in \(app), which may delete items")
            case "return": return .confirm("Press Command-Return in \(app), which may send or submit")
            case "q": return .confirm("Quit \(app)")
            case "d"
            where combo.flags.contains(.maskShift)
                && mail.contains(bundleID: observation.bundleID, name: observation.appName):
                return .confirm("Send the message in \(app)")
            default: return .allow
            }
        }
        if combo.key == "return", let reason = returnReason(in: observation, app: app) {
            return .confirm("Press Return in \(app), which may \(reason)")
        }
        if ["return", "space"].contains(combo.key), let focused = observation.focusedElement, isConsequential(focused) {
            return .confirm("Press \(name(of: focused)) in \(app)")
        }
        return .allow
    }

    private static func returnReason(in observation: PilotObservation, app: String) -> String? {
        if messaging.contains(bundleID: observation.bundleID, name: observation.appName) { return "send the message" }
        if browsers.contains(bundleID: observation.bundleID, name: observation.appName),
            let focused = observation.focusedElement, role(of: focused) == "TextArea"
        {
            return "send or submit the text"
        }
        return nil
    }

    private static func role(of element: PilotElement) -> String {
        element.role.hasPrefix("AX") ? String(element.role.dropFirst(2)) : element.role
    }

    private static func name(of element: PilotElement) -> String {
        let label = element.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return label.count > 60 ? "\(label.prefix(60))..." : label
    }
}
