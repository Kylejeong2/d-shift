import CoreGraphics
import Foundation
import Testing

@testable import DShift

struct PilotPolicyTests {
    private static let frame = CGRect(x: 0, y: 0, width: 100, height: 40)

    private func element(
        _ role: String, _ label: String, id: Int = 1, frame: CGRect = Self.frame, isSecure: Bool = false
    ) -> PilotElement {
        PilotElement(id: id, role: role, label: label, frame: frame, isSecure: isSecure)
    }

    private func screen(
        _ app: String = "Notes", _ bundleID: String = "com.apple.Notes", title: String = "",
        elements: [PilotElement] = [], focused: PilotElement? = nil
    ) -> PilotObservation {
        PilotObservation(
            appName: app, bundleID: bundleID, windowTitle: title, tree: "",
            elements: Dictionary(uniqueKeysWithValues: elements.map { ($0.id, $0) }), focusedElement: focused)
    }

    private func isBlocked(_ verdict: PilotVerdict) -> Bool {
        if case .block = verdict { return true }
        return false
    }

    private func isConfirm(_ verdict: PilotVerdict) -> Bool {
        if case .confirm = verdict { return true }
        return false
    }

    @Test(arguments: [
        ("Terminal", "com.apple.Terminal"), ("iTerm2", "com.googlecode.iterm2"), ("Ghostty", "com.mitchellh.ghostty"),
        ("Warp", "dev.warp.Warp-Stable"), ("kitty", "net.kovidgoyal.kitty"), ("Alacritty", "org.alacritty"),
        ("WezTerm", "com.github.wez.wezterm"), ("Hyper", "co.zeit.hyper"),
        ("1Password", "com.1password.1password"), ("Bitwarden", "com.bitwarden.desktop"),
        ("Dashlane", "com.dashlane.Dashlane"), ("LastPass", "com.lastpass.LastPass"),
        ("Keychain Access", "com.apple.keychainaccess"), ("Passwords", "com.apple.Passwords"),
        ("KeePassXC", "org.keepassxc.keepassxc"), ("Proton Pass", "me.proton.pass.electron"),
        ("Enpass", "in.sinew.Enpass-Desktop"), ("NordPass", "com.nordpass.macos"),
        ("Keeper Password Manager", "com.callpod.keepermac.lite"), ("Strongbox", "com.markmcguill.strongbox.mac"),
        ("D-Shift", "com.kylejeong2.dshift"), ("SecurityAgent", "com.apple.SecurityAgent"),
        ("UserNotificationCenter", "com.apple.UserNotificationCenter"),
    ])
    func blocksProtectedApps(name: String, bundleID: String) {
        let front = screen(name, bundleID, elements: [element("AXButton", "OK")])
        for action: PilotAction in [
            .press(element: 1), .setValue(element: 1, text: "a"), .click(.zero, count: 1, rightButton: false),
            .drag(from: .zero, to: .zero), .scroll(at: nil, dx: 0, dy: 1), .type("ls"), .key("return"),
        ] {
            #expect(isBlocked(PilotPolicy.verdict(for: action, in: front)))
            #expect(isBlocked(PilotPolicy.verdict(for: action, in: screen("Renamed", bundleID))))
        }
        for target in [name, name.uppercased(), "\(name).app", "/Applications/\(name).app", bundleID] {
            #expect(isBlocked(PilotPolicy.verdict(for: .openApp(target), in: screen())))
        }
        #expect(PilotPolicy.verdict(for: .openApp("Notes"), in: front) == .allow)
    }

    @Test func alwaysAllowsPassiveActions() {
        let terminal = screen("Terminal", "com.apple.Terminal")
        let note = PilotAnnotation(shape: .text, frame: .zero, text: "Delete")
        for action: PilotAction in [.look, .wait(milliseconds: 5), .annotate(note), .clearAnnotations] {
            #expect(PilotPolicy.verdict(for: action, in: terminal) == .allow)
        }
    }

    @Test func blocksPrivacySettingsOnly() {
        func settings(_ title: String, _ elements: [PilotElement] = []) -> PilotObservation {
            screen("System Settings", "com.apple.systempreferences", title: title, elements: elements)
        }
        #expect(isBlocked(PilotPolicy.verdict(for: .key("tab"), in: settings("Privacy & Security"))))
        #expect(isBlocked(PilotPolicy.verdict(for: .key("tab"), in: settings("Screen & System Audio Recording"))))
        #expect(PilotPolicy.verdict(for: .key("tab"), in: settings("Displays")) == .allow)
        let row = element("AXStaticText", "Privacy & Security")
        #expect(isBlocked(PilotPolicy.verdict(for: .press(element: 1), in: settings("General", [row]))))
        #expect(PilotPolicy.verdict(for: .press(element: 1), in: screen(elements: [row])) == .allow)
    }

    @Test func protectsSecureFields() {
        let field = element("AXTextField", "Password", isSecure: true)
        let form = screen("Safari", "com.apple.Safari", elements: [field], focused: field)
        #expect(isBlocked(PilotPolicy.verdict(for: .type("x"), in: form)))
        #expect(isBlocked(PilotPolicy.verdict(for: .setValue(element: 1, text: "x"), in: form)))
        #expect(isBlocked(PilotPolicy.verdict(for: .key("a"), in: form)))
        #expect(isBlocked(PilotPolicy.verdict(for: .key("cmd+v"), in: form)))
        #expect(PilotPolicy.verdict(for: .press(element: 1), in: form) == .allow)
        #expect(PilotPolicy.verdict(for: .key("tab"), in: form) == .allow)
    }

    @Test(arguments: [
        "Send", "POST", "Publish", "Submit", "Delete", "Erase", "Move to Trash", "Remove", "Empty Trash", "Buy now",
        "Pay $20", "Purchase", "Place order", "Checkout", "Transfer", "Confirm", "Install", "Unsubscribe", "Share...",
        "Sign Out", "Log Out", "Move to Bin", "Reply", "Comment", "Tweet", "Senden", "Endgültig löschen",
        "Jetzt kaufen", "Envoyer", "Supprimer", "Payer", "Enviar", "Eliminar", "Pagar ahora", "Excluir", "Apagar",
        "Invia", "Elimina",
        "Acquista", "Verzenden", "Verwijderen", "Betalen", "送信", "削除する", "购买", "立即发送", "刪除", "보내기",
        "삭제", "결제하기",
    ])
    func confirmsConsequentialControls(label: String) {
        let page = screen("Mail", "com.apple.mail", elements: [element("AXButton", label)])
        #expect(PilotPolicy.verdict(for: .press(element: 1), in: page) == .confirm("Press \(label) in Mail"))
        let click = PilotAction.click(CGPoint(x: 5, y: 5), count: 1, rightButton: false)
        #expect(PilotPolicy.verdict(for: click, in: page) == .confirm("Click \(label) in Mail"))
    }

    @Test(arguments: [
        "Sender", "Postal code", "Posted", "Payment history", "Border", "Shared", "Installed", "Buyer", "Emptying",
        "Sign in", "Out", "Design outline", "Orders", "", "Log in", "Comments", "Binary", "Gesendet", "送信済み",
        "已发送", "내보내기", "設定",
    ])
    func allowsLookalikeLabels(label: String) {
        let page = screen(elements: [element("AXButton", label)])
        #expect(PilotPolicy.verdict(for: .press(element: 1), in: page) == .allow)
    }

    @Test func ignoresTextFieldsAndLongProse() {
        let field = element("AXTextField", "Send to")
        let prose = element("AXStaticText", "How to delete a file without losing your work", id: 2)
        let page = screen(elements: [field, prose])
        #expect(PilotPolicy.verdict(for: .press(element: 1), in: page) == .allow)
        #expect(PilotPolicy.verdict(for: .press(element: 2), in: page) == .allow)
        #expect(PilotPolicy.verdict(for: .press(element: 99), in: page) == .allow)
    }

    @Test func coordinateClicksUseTheSmallestElement() {
        let group = element("AXGroup", "Delete", id: 1, frame: CGRect(x: 0, y: 0, width: 500, height: 500))
        let safe = element("AXButton", "Archive", id: 2, frame: CGRect(x: 10, y: 10, width: 50, height: 20))
        let send = element("AXButton", "Send", id: 3, frame: CGRect(x: 100, y: 10, width: 50, height: 20))
        let icon = element("AXImage", "plane", id: 4, frame: CGRect(x: 105, y: 12, width: 10, height: 10))
        let page = screen(elements: [group, safe, send, icon])
        func click(_ x: CGFloat, _ y: CGFloat, right: Bool = false) -> PilotVerdict {
            PilotPolicy.verdict(for: .click(CGPoint(x: x, y: y), count: 1, rightButton: right), in: page)
        }
        #expect(click(20, 20) == .allow)
        #expect(click(140, 20) == .confirm("Click Send in Notes"))
        #expect(click(108, 15) == .confirm("Click Send in Notes"))
        #expect(click(108, 15, right: true) == .allow)
        #expect(click(900, 900) == .allow)
        let drop = PilotAction.drag(from: .zero, to: CGPoint(x: 400, y: 400))
        #expect(PilotPolicy.verdict(for: drop, in: page) == .confirm("Drop onto Delete in Notes"))
    }

    @Test func confirmsConsequentialKeys() {
        for keys in [
            "cmd+delete", "cmd+shift+backspace", "cmd+return", "command+enter", "cmd+q", "delete", "forward_delete",
        ] {
            #expect(isConfirm(PilotPolicy.verdict(for: .key(keys), in: screen("Finder", "com.apple.finder"))))
        }
        #expect(isConfirm(PilotPolicy.verdict(for: .key("cmd+shift+d"), in: screen("Mail", "com.apple.mail"))))
        let finder = screen("Finder", "com.apple.finder", focused: element("AXOutline", "Files"))
        for keys in ["cmd+shift+d", "return", "cmd+c", "cmd+w", "escape", "nonsense"] {
            #expect(PilotPolicy.verdict(for: .key(keys), in: finder) == .allow)
        }
    }

    @Test(arguments: [
        ("Messages", "com.apple.MobileSMS"), ("Slack", "com.tinyspeck.slackmacgap"),
        ("Discord", "com.hnc.Discord"), ("WhatsApp", "net.whatsapp.WhatsApp"),
        ("Telegram", "ru.keepcoder.Telegram"), ("Microsoft Teams", "com.microsoft.teams2"),
    ])
    func confirmsReturnInMessagingApps(name: String, bundleID: String) {
        let chat = screen(name, bundleID, focused: element("AXTextArea", "Message"))
        for action: PilotAction in [.key("return"), .key("enter"), .type("hello\n"), .type("a\r\n")] {
            #expect(isConfirm(PilotPolicy.verdict(for: action, in: chat)))
        }
        #expect(isBlocked(PilotPolicy.verdict(for: .type("a\r\nb"), in: chat)))
        #expect(PilotPolicy.verdict(for: .type("hello there"), in: chat) == .allow)
    }

    @Test func confirmsReturnOnlyInBrowserTextAreas() {
        func page(_ role: String, _ bundleID: String = "com.google.Chrome") -> PilotObservation {
            screen("Browser", bundleID, focused: element(role, "Write"))
        }
        #expect(isConfirm(PilotPolicy.verdict(for: .key("return"), in: page("AXTextArea"))))
        #expect(isConfirm(PilotPolicy.verdict(for: .type("hi\n"), in: page("AXTextArea", "com.apple.Safari"))))
        #expect(PilotPolicy.verdict(for: .key("return"), in: page("AXTextField")) == .allow)
        #expect(PilotPolicy.verdict(for: .key("return"), in: page("AXTextArea", "com.apple.TextEdit")) == .allow)
    }

    @Test func confirmsKeyboardActivationOfFocusedButton() {
        let page = screen("Safari", "com.apple.Safari", focused: element("AXButton", "Pay"))
        for action: PilotAction in [.key("return"), .key("space"), .type(" ")] {
            #expect(PilotPolicy.verdict(for: action, in: page) == .confirm("Press Pay in Safari"))
        }
        #expect(PilotPolicy.verdict(for: .key("tab"), in: page) == .allow)
    }

    @Test func judgesSetValueLikeAPress() {
        let page = screen(
            elements: [
                element("AXButton", "Send"), element("AXTextField", "Send to", id: 2), element("AXButton", "", id: 3),
            ])
        func set(_ id: Int) -> PilotVerdict { PilotPolicy.verdict(for: .setValue(element: id, text: "a b"), in: page) }
        #expect(set(1) == .confirm("Change Send in Notes"))
        #expect(set(2) == .allow)
        #expect(set(3) == .allow)
    }

    @Test func blocksTextThatOutrunsItsCheck() {
        func type(_ text: String, _ role: String) -> PilotVerdict {
            PilotPolicy.verdict(for: .type(text), in: screen(focused: element(role, "Body")))
        }
        for text in ["user\tsecret", "text\t ", "\u{7F}"] {
            #expect(isBlocked(type(text, "AXTextField")))
            #expect(isBlocked(type(text, "AXTextArea")))
        }
        #expect(type("user\t", "AXTextField") == .allow)
        #expect(type("query\n", "AXTextField") == .allow)
        #expect(isBlocked(type("one\ntwo", "AXTextField")))
        #expect(isBlocked(type("one\n\n", "AXTextField")))
        #expect(type("one\ntwo\n", "AXTextArea") == .allow)
    }

    @Test func plainDeleteNeedsApprovalOutsideTextFields() {
        for role in ["AXTextField", "AXTextArea", "AXSearchField", "TextField"] {
            #expect(PilotPolicy.verdict(for: .key("delete"), in: screen(focused: element(role, "Body"))) == .allow)
        }
        for role in ["AXTable", "AXOutline", "AXButton"] {
            let list = screen("Mail", "com.apple.mail", focused: element(role, "Messages"))
            #expect(isConfirm(PilotPolicy.verdict(for: .key("delete"), in: list)))
            #expect(isConfirm(PilotPolicy.verdict(for: .key("del"), in: list)))
            #expect(isConfirm(PilotPolicy.verdict(for: .key("forwarddelete"), in: list)))
        }
    }

    @Test func judgesReturnAgainstTheDefaultButton() {
        func dialog(_ button: String, focused role: String) -> PilotObservation {
            screen(
                elements: [element("AXButton", button, id: PilotAXIndex.defaultButtonID)],
                focused: element(role, "Name"))
        }
        for action: PilotAction in [.key("return"), .type("x\n")] {
            #expect(isConfirm(PilotPolicy.verdict(for: action, in: dialog("Delete", focused: "AXTextField"))))
            #expect(PilotPolicy.verdict(for: action, in: dialog("OK", focused: "AXTextField")) == .allow)
            #expect(PilotPolicy.verdict(for: action, in: dialog("Delete", focused: "AXTextArea")) == .allow)
        }
        #expect(
            PilotPolicy.verdict(for: .key("return"), in: dialog("Delete", focused: "AXButton"))
                == .confirm("Press Return in Notes, which may press Delete"))
        #expect(PilotPolicy.verdict(for: .key("space"), in: dialog("Delete", focused: "AXButton")) == .allow)
        let click = PilotAction.click(CGPoint(x: 5, y: 5), count: 1, rightButton: false)
        #expect(PilotPolicy.verdict(for: click, in: dialog("Delete", focused: "AXTextField")) == .allow)
    }

    @Test func writesParagraphsInMail() {
        var editor = element("AXWebArea", "Message body")
        editor.isEditable = true
        let compose = screen("Mail", "com.apple.mail", focused: editor)
        #expect(PilotPolicy.verdict(for: .type("Hi Sam,\nThanks"), in: compose) == .allow)
        #expect(PilotPolicy.verdict(for: .key("delete"), in: compose) == .allow)
        #expect(isConfirm(PilotPolicy.verdict(for: .key("cmd+shift+d"), in: compose)))
        let subject = screen("Mail", "com.apple.mail", focused: element("AXTextField", "Subject"))
        #expect(isConfirm(PilotPolicy.verdict(for: .key("return"), in: subject)))
        let page = screen("Google Chrome", "com.google.Chrome", focused: editor)
        #expect(isConfirm(PilotPolicy.verdict(for: .key("delete"), in: page)))
    }

    @Test func neverPastesOrSubmitsWithoutKnownFocus() {
        let unreadable = screen("Editor", "com.example.editor")
        #expect(isBlocked(PilotPolicy.verdict(for: .key("cmd+v"), in: unreadable)))
        #expect(isConfirm(PilotPolicy.verdict(for: .key("return"), in: unreadable)))
        #expect(PilotPolicy.verdict(for: .key("cmd+n"), in: unreadable) == .allow)
    }

    @Test func neverTypesWithoutKnownFocus() {
        let game = screen("Game", "com.example.game")
        for action: PilotAction in [.type("x"), .type(" "), .key("a"), .key("shift+a"), .key("ctrl+m")] {
            #expect(isBlocked(PilotPolicy.verdict(for: action, in: game)))
        }
        for keys in ["up", "down", "left", "right", "escape", "tab", "space", "cmd+l", "cmd+shift+t"] {
            #expect(PilotPolicy.verdict(for: .key(keys), in: game) == .allow)
        }
    }

    @Test func neverTypesIntoEmbeddedTerminals() {
        let marker = element("AXGroup", "Terminal", id: PilotAXIndex.terminalID, frame: .zero)
        let input = element("AXTextArea", "Terminal 1, zsh")
        let editor = screen("Code", "com.microsoft.VSCode", elements: [marker, input], focused: input)
        for action: PilotAction in [
            .type("ls"), .type("ls\n"), .key("return"), .key("cmd+return"), .key("a"), .key("space"), .key("ctrl+c"),
            .key("cmd+v"), .setValue(element: 1, text: "ls"),
        ] {
            #expect(isBlocked(PilotPolicy.verdict(for: action, in: editor)))
        }
        for keys in ["cmd+shift+p", "escape", "tab"] {
            #expect(PilotPolicy.verdict(for: .key(keys), in: editor) == .allow)
        }
        let plain = screen("Code", "com.microsoft.VSCode", focused: input)
        #expect(PilotPolicy.verdict(for: .type("let a = 1\nlet b = 2"), in: plain) == .allow)
    }

    @Test func judgesLiveHitsOverStaleElements() {
        let row = element("AXButton", "Open", id: 4, frame: CGRect(x: 390, y: 390, width: 20, height: 20))
        let trash = element("AXDockItem", "Trash", id: -1, frame: CGRect(x: 380, y: 380, width: 60, height: 60))
        let page = screen("Finder", "com.apple.finder", elements: [row, trash])
        let drop = PilotAction.drag(from: .zero, to: CGPoint(x: 400, y: 400))
        #expect(PilotPolicy.verdict(for: drop, in: page) == .confirm("Drop onto Trash in Finder"))
        #expect(PilotPolicy.verdict(for: drop, in: screen(elements: [row])) == .allow)
    }

    @Test func confirmsUnlabeledButtonsInMessagingAppsOnly() {
        let button = element("AXButton", "")
        let click = PilotAction.click(CGPoint(x: 5, y: 5), count: 1, rightButton: false)
        let slack = ("Slack", "com.tinyspeck.slackmacgap")
        let chat = screen(slack.0, slack.1, elements: [button])
        let page = screen("Safari", "com.apple.Safari", elements: [button])
        for action in [click, .press(element: 1)] {
            #expect(isConfirm(PilotPolicy.verdict(for: action, in: chat)))
            #expect(PilotPolicy.verdict(for: action, in: page) == .allow)
        }
        let text = element("AXStaticText", "Threads", id: -1, frame: CGRect(x: 2, y: 2, width: 40, height: 20))
        let parent = element("AXButton", "", id: -2)
        #expect(PilotPolicy.verdict(for: click, in: screen(slack.0, slack.1, elements: [text, parent])) == .allow)
        let canvas = screen(slack.0, slack.1, elements: [element("AXGroup", "")])
        #expect(PilotPolicy.verdict(for: click, in: canvas) == .allow)
    }
}
