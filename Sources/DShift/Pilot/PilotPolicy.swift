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
            "passwords", "keepassxc", "keepassx", "keepassium", "macpass", "proton pass", "enpass", "nordpass",
            "keeper", "keeper password manager", "strongbox", "strongbox pro",
        ],
        bundlePrefixes: [
            "com.1password.", "com.agilebits.", "com.bitwarden.", "com.dashlane.", "com.lastpass.",
            "com.apple.keychainaccess", "com.apple.passwords", "org.keepassxc.", "com.keepassium.",
            "com.hicknhack.macpass", "me.proton.pass", "in.sinew.enpass", "com.nordpass.", "com.nordsec.nordpass",
            "com.callpod.keeper", "com.keepersecurity.", "com.markmcguill.strongbox",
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
    private static let mail = AppGroup(
        names: ["mail", "microsoft outlook", "outlook"], bundlePrefixes: ["com.apple.mail", "com.microsoft.outlook"])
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
        "subscribe", "reset", "deploy", "merge", "bin", "reply", "comment", "tweet", "logout",
        "senden", "sende", "absenden", "abschicken", "verschicken", "löschen", "lösche", "papierkorb", "kaufen",
        "bestellen", "bezahlen", "zahlen", "veröffentlichen",
        "envoyer", "envoyez", "envoie", "supprimer", "supprimez", "effacer", "corbeille", "acheter", "achetez", "payer",
        "payez", "publier", "publiez",
        "enviar", "envía", "envia", "envie", "eliminar", "elimina", "borrar", "suprimir", "papelera", "comprar",
        "pagar", "publicar",
        "excluir", "apagar", "lixo", "lixeira",
        "invia", "inviare", "eliminare", "cancella", "cancellare", "cestino", "acquista", "acquistare", "compra",
        "comprare", "paga", "pagare", "pubblica", "pubblicare",
        "verzenden", "verzend", "versturen", "verstuur", "verwijderen", "verwijder", "prullenmand", "prullenbak",
        "kopen", "koop", "betalen", "betaal", "publiceren", "publiceer",
    ]
    private static let consequentialPairs: Set<String> = ["sign out", "log out"]
    private static let consequentialPhrases = [
        "送信", "削除", "ゴミ箱", "購入", "支払", "公開", "投稿",
        "发送", "删除", "废纸篓", "购买", "付款", "支付", "发布",
        "傳送", "刪除", "垃圾桶", "購買", "發佈", "發布",
        "보내기", "전송", "삭제", "휴지통", "구매", "구입", "결제", "지불", "게시",
    ]
    private static let passivePhrases = [
        "送信済", "削除済", "購入済", "支払済", "公開済", "投稿済", "非公開",
        "已发送", "已删除", "已购买", "已付款", "已支付", "已发布", "已傳送", "已刪除", "已購買", "已發佈", "已發布",
        "내보내기", "게시물",
    ]
    private static let maxPassiveWords = 5
    private static let maxPassiveCharacters = 20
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
            guard let element = observation.elements[id] else { return .allow }
            if element.isSecure { return .block(secureReason) }
            if isInTerminal(observation) { return .block(terminalReason) }
            return pointerVerdict([element], verb: "Change", app: app, observation: observation)
        case .type(let text):
            return typeVerdict(text, app: app, observation: observation)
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

    static func isBrowser(bundleID: String, name: String = "") -> Bool {
        browsers.contains(bundleID: bundleID, name: name)
    }

    static func isConsequential(_ element: PilotElement) -> Bool {
        if isTextEntry(element) { return false }
        let isControl = PilotAXIndex.controlRoles.contains("AX" + role(of: element))
        let label = element.label.lowercased()
        let words = label.split { !$0.isLetter }
        if isControl || words.count <= maxPassiveWords {
            if words.contains(where: { consequentialWords.contains(String($0)) }) { return true }
            if zip(words, words.dropFirst()).contains(where: { consequentialPairs.contains("\($0) \($1)") }) {
                return true
            }
        }
        // Chinese and Japanese labels have no spaces, so length stands in for the word count.
        guard isControl || label.count <= maxPassiveCharacters else { return false }
        let active = passivePhrases.reduce(label) { $0.replacingOccurrences(of: $1, with: " ") }
        return consequentialPhrases.contains { active.contains($0) }
    }

    /// What a pointer event reaches: the live hit test first, then the best match in the last observation.
    static func targets(at point: CGPoint, in observation: PilotObservation) -> [PilotElement] {
        let hits = observation.elements.values.filter { PilotAXIndex.hitIDs.contains($0.id) }.sorted { $0.id > $1.id }
        let containing = observation.elements.values.filter { $0.id >= 0 && $0.frame.contains(point) }
            .sorted { ($0.frame.width * $0.frame.height, $1.id) < ($1.frame.width * $1.frame.height, $0.id) }
        guard let smallest = containing.first else { return hits }
        let control = containing.first { PilotAXIndex.controlRoles.contains("AX" + role(of: $0)) }
        return hits + (control == nil || control == smallest ? [smallest] : [smallest, control].compactMap { $0 })
    }

    private static let secureReason = "Pilot never types into password fields."
    private static let terminalReason = "Pilot never types into terminals."
    private static let unknownFocusReason =
        "Pilot can't tell which field has keyboard focus, so it won't type. Click the field, then try again."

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
        guard let name = consequentialName(among: elements, in: observation) else { return .allow }
        return .confirm("\(verb) \(name) in \(app)")
    }

    private static func consequentialName(
        among elements: [PilotElement], in observation: PilotObservation
    ) -> String? {
        if let element = elements.first(where: isConsequential) { return name(of: element) }
        guard messaging.contains(bundleID: observation.bundleID, name: observation.appName) else { return nil }
        let hasUnlabeledButton = elements.contains { button in
            role(of: button) == "Button" && button.label.isEmpty
                && !elements.contains { !$0.label.isEmpty && button.frame.contains($0.frame) }
        }
        return hasUnlabeledButton ? "an unlabeled button" : nil
    }

    private static func typeVerdict(_ text: String, app: String, observation: PilotObservation) -> PilotVerdict {
        do { try PilotHands.validate(text) } catch { return .block(error.localizedDescription) }
        guard let focused = observation.focusedElement else { return .block(unknownFocusReason) }
        if focused.isSecure { return .block(secureReason) }
        if isInTerminal(observation) { return .block(terminalReason) }

        let newline = text.firstIndex(where: \.isNewline)
        let reason = newline == nil ? nil : returnReason(in: observation)
        if let newline, text.index(after: newline) != text.endIndex,
            reason != nil || !isMultiline(focused, in: observation)
        {
            return .block("A new line here may submit or move focus. Type one line per action.")
        }
        if let reason { return .confirm("Type a new line in \(app), which may \(reason)") }
        if newline != nil || text.contains(" "), let name = consequentialName(among: [focused], in: observation) {
            return .confirm("Press \(name) in \(app)")
        }
        return .allow
    }

    private static func keyVerdict(
        _ combo: PilotKeyCombo, app: String, observation: PilotObservation
    ) -> PilotVerdict {
        if observation.focusedElement?.isSecure == true, !keysAllowedInSecureFields.contains(combo.key) {
            return .block(secureReason)
        }
        let command = combo.flags.contains(.maskCommand)
        let isCharacter = combo.key.count == 1
        if isInTerminal(observation) {
            let types = command ? combo.key == "v" : isCharacter || combo.key == "space"
            if types || combo.key == "return" { return .block(terminalReason) }
        }
        if observation.focusedElement == nil {
            if isCharacter, !command || combo.key == "v" { return .block(unknownFocusReason) }
            if combo.key == "return" { return .confirm("Press Return in \(app), where Pilot can't see what has focus") }
        }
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
        if ["delete", "forwarddelete"].contains(combo.key), !isEditingText(in: observation) {
            return .confirm("Press Delete in \(app), which may delete the selected items")
        }
        if combo.key == "return", let reason = returnReason(in: observation) {
            return .confirm("Press Return in \(app), which may \(reason)")
        }
        if ["return", "space"].contains(combo.key), let focused = observation.focusedElement,
            let name = consequentialName(among: [focused], in: observation)
        {
            return .confirm("Press \(name) in \(app)")
        }
        return .allow
    }

    private static func isInTerminal(_ observation: PilotObservation) -> Bool {
        observation.elements[PilotAXIndex.terminalID] != nil
    }

    private static func isTextEntry(_ element: PilotElement) -> Bool {
        PilotAXIndex.entryRoles.contains("AX" + role(of: element))
    }

    private static func isEditingText(in observation: PilotObservation) -> Bool {
        guard let focused = observation.focusedElement else { return false }
        return isTextEntry(focused) || isMultiline(focused, in: observation)
    }

    /// Browsers let a page's selection be set even when the page can't be edited, so only the role counts there.
    private static func isMultiline(_ element: PilotElement, in observation: PilotObservation) -> Bool {
        if role(of: element) == "TextArea" { return true }
        return element.isEditable && !isTextEntry(element)
            && !isBrowser(bundleID: observation.bundleID, name: observation.appName)
    }

    private static func returnReason(in observation: PilotObservation) -> String? {
        let isMail = mail.contains(bundleID: observation.bundleID, name: observation.appName)
        if isMail, let focused = observation.focusedElement, isMultiline(focused, in: observation) { return nil }
        if messaging.contains(bundleID: observation.bundleID, name: observation.appName) { return "send the message" }
        if browsers.contains(bundleID: observation.bundleID, name: observation.appName),
            let focused = observation.focusedElement, role(of: focused) == "TextArea"
        {
            return "send or submit the text"
        }
        // Return adds a line in a multi-line field and presses the window's default button everywhere else.
        if observation.focusedElement.map({ isMultiline($0, in: observation) }) != true,
            let button = observation.elements[PilotAXIndex.defaultButtonID], isConsequential(button)
        {
            return "press \(name(of: button))"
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
