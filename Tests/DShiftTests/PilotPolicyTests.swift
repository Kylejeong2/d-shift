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
        "Sign Out",
    ])
    func confirmsConsequentialControls(label: String) {
        let page = screen("Mail", "com.apple.mail", elements: [element("AXButton", label)])
        #expect(PilotPolicy.verdict(for: .press(element: 1), in: page) == .confirm("Press \(label) in Mail"))
        let click = PilotAction.click(CGPoint(x: 5, y: 5), count: 1, rightButton: false)
        #expect(PilotPolicy.verdict(for: click, in: page) == .confirm("Click \(label) in Mail"))
    }

    @Test(arguments: [
        "Sender", "Postal code", "Posted", "Payment history", "Border", "Shared", "Installed", "Buyer", "Emptying",
        "Sign in", "Out", "Design outline", "Orders", "",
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
        let safe = element("AXButton", "Reply", id: 2, frame: CGRect(x: 10, y: 10, width: 50, height: 20))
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
        for keys in ["cmd+delete", "cmd+shift+backspace", "cmd+return", "command+enter", "cmd+q"] {
            #expect(isConfirm(PilotPolicy.verdict(for: .key(keys), in: screen("Finder", "com.apple.finder"))))
        }
        #expect(isConfirm(PilotPolicy.verdict(for: .key("cmd+shift+d"), in: screen("Mail", "com.apple.mail"))))
        for keys in ["cmd+shift+d", "delete", "return", "cmd+c", "cmd+w", "escape", "nonsense"] {
            #expect(PilotPolicy.verdict(for: .key(keys), in: screen("Finder", "com.apple.finder")) == .allow)
        }
    }

    @Test(arguments: [
        ("Messages", "com.apple.MobileSMS"), ("Mail", "com.apple.mail"), ("Slack", "com.tinyspeck.slackmacgap"),
        ("Discord", "com.hnc.Discord"), ("WhatsApp", "net.whatsapp.WhatsApp"),
        ("Telegram", "ru.keepcoder.Telegram"), ("Microsoft Teams", "com.microsoft.teams2"),
    ])
    func confirmsReturnInMessagingApps(name: String, bundleID: String) {
        let chat = screen(name, bundleID, focused: element("AXTextArea", "Message"))
        for action: PilotAction in [.key("return"), .key("enter"), .type("hello\n"), .type("a\r\nb")] {
            #expect(isConfirm(PilotPolicy.verdict(for: action, in: chat)))
        }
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
}
