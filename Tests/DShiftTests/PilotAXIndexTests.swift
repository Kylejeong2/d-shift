import ApplicationServices
import Darwin
import Foundation
import Testing

@testable import DShift

struct PilotAXIndexTests {
    private func values(
        role: String, subrole: String = "", title: String = "", value: AnyObject = "" as CFString, detail: String = ""
    ) throws -> [AnyObject] {
        var error = AXError.attributeUnsupported
        var origin = CGPoint(x: 110, y: 220)
        var size = CGSize(width: 80, height: 30)
        let missing = try #require(AXValueCreate(.axError, &error))
        return [
            role as CFString, subrole as CFString, title as CFString, value, detail as CFString, missing, missing,
            kCFBooleanTrue, missing, try #require(AXValueCreate(.cgPoint, &origin)),
            try #require(AXValueCreate(.cgSize, &size)), [AXUIElementCreateApplication(getpid())] as CFArray,
        ]
    }

    private func line(_ node: PilotAXIndex.Node, isFocused: Bool = false) -> String {
        let element = PilotElement(
            id: 12, role: node.role, label: node.label, frame: CGRect(x: 10, y: 20, width: 80, height: 30),
            isSecure: node.isSecure)
        return PilotAXIndex.line(for: element, node: node, isFocused: isFocused)
    }

    @Test func parsesAttributesAndMissingValues() throws {
        let (node, children) = PilotAXIndex.parse(try values(role: "AXButton", title: " Send ", detail: "Send"))
        #expect(node.role == "AXButton")
        #expect(node.label == "Send")
        #expect(node.placeholder.isEmpty)
        #expect(node.isEnabled)
        #expect(!node.isSelected)
        #expect(node.frame == CGRect(x: 110, y: 220, width: 80, height: 30))
        #expect(children.count == 1)
        #expect(PilotAXIndex.parse([]).node == PilotAXIndex.Node())
    }

    @Test func neverKeepsSecureValues() throws {
        let raw = try values(
            role: "AXTextField", subrole: "AXSecureTextField", title: "Password", value: "hunter2" as CFString)
        let node = PilotAXIndex.parse(raw).node
        #expect(node.isSecure)
        #expect(node.value.isEmpty)
        #expect(line(node) == "12 TextField \"Password\" secure [10,20 80x30]")

        var leaked = node
        leaked.value = "hunter2"
        #expect(!line(leaked).contains("hunter2"))
    }

    @Test func formatsCompactLines() {
        var button = PilotAXIndex.Node(role: "AXButton", title: "Send")
        #expect(line(button) == "12 Button \"Send\" [10,20 80x30]")
        #expect(line(button, isFocused: true) == "12 Button \"Send\" [10,20 80x30] FOCUSED")
        button.isEnabled = false
        #expect(line(button) == "12 Button \"Send\" disabled [10,20 80x30]")

        let field = PilotAXIndex.Node(role: "AXTextField", value: "one\ntwo", placeholder: "Search")
        #expect(line(field) == "12 TextField \"Search\" = \"one two\" [10,20 80x30]")
        #expect(line(PilotAXIndex.Node(role: "AXStaticText", value: "Hi")) == "12 StaticText \"Hi\" [10,20 80x30]")
    }

    @Test func showsToggleState() throws {
        let node = PilotAXIndex.parse(try values(role: "AXCheckBox", title: "Wi-Fi", value: NSNumber(value: 1))).node
        #expect(node.isOn == true)
        #expect(line(node) == "12 CheckBox \"Wi-Fi\" on [10,20 80x30]")
    }

    @Test func truncatesLongText() {
        let long = String(repeating: "a", count: 2000)
        #expect(line(PilotAXIndex.Node(role: "AXTextArea", value: long)).count < 550)
        #expect(line(PilotAXIndex.Node(role: "AXStaticText", value: long)).count < 350)
    }

    @Test func listsControlsAndTextButNotEmptyContainers() {
        #expect(PilotAXIndex.Node(role: "AXButton").isListed)
        #expect(PilotAXIndex.Node(role: "AXTextArea").isListed)
        #expect(PilotAXIndex.Node(role: "AXGroup", detail: "Toolbar").isListed)
        #expect(!PilotAXIndex.Node(role: "AXGroup").isListed)
        #expect(!PilotAXIndex.Node(role: "AXImage").isListed)
        #expect(!PilotAXIndex.Node(role: "AXWindow", title: "Inbox").isListed)
    }

    @Test func clipsToTheVisiblePart() {
        let clip = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(
            PilotAXIndex.visibleFrame(CGRect(x: 80, y: 10, width: 50, height: 20), in: clip)
                == CGRect(x: 80, y: 10, width: 20, height: 20))
        #expect(PilotAXIndex.visibleFrame(CGRect(x: 200, y: 0, width: 50, height: 20), in: clip) == nil)
        #expect(PilotAXIndex.visibleFrame(CGRect(x: 10, y: 99.5, width: 50, height: 20), in: clip) == nil)
        #expect(PilotAXIndex.visibleFrame(CGRect(x: 10, y: 10, width: 0, height: 20), in: clip) == nil)
    }

    @Test func namesTheTrashAndWindowButtons() {
        let trash = PilotAXIndex.Node(role: "AXDockItem", subrole: "AXTrashDockItem", title: "Papierkorb")
        #expect(trash.label == "Trash")
        #expect(PilotAXIndex.Node(role: "AXButton", subrole: "AXCloseButton").label == "Close")
        #expect(PilotAXIndex.Node(role: "AXButton", subrole: "AXCloseButton", title: "Done").label == "Done")
        #expect(PilotAXIndex.Node(role: "AXButton").label.isEmpty)
    }

    @Test func recognizesEmbeddedTerminals() {
        func isTerminal(_ description: String = "", names: [String] = [], classes: [String] = []) -> Bool {
            PilotAXIndex.isTerminal(roleDescription: description, names: names, classes: classes)
        }
        #expect(isTerminal("terminal"))
        #expect(isTerminal(names: ["Terminal 1, zsh"]))
        #expect(isTerminal(names: ["", "Terminal"]))
        #expect(isTerminal(names: ["Terminal, bash"]))
        #expect(isTerminal(classes: ["xterm-helper-textarea"]))
        #expect(isTerminal(classes: ["focus", "jp-Terminal"]))
        #expect(!isTerminal("text field", names: ["terminal.swift, Editor Group 1"], classes: ["monaco-editor"]))
        #expect(!isTerminal(names: ["Airport terminal", "Terminals", "Terminal ID", "Terminal 2 gate"]))
        #expect(!isTerminal())
    }

    @Test func restartsCaptureWhenPrivateAppsChange() {
        func exposes(_ running: Set<pid_t>, known: Set<pid_t>, hidden: Set<pid_t>, onScreen: Set<pid_t>) -> Bool {
            PilotScreenFeed.exposesPrivateApps(running: running, known: known, hidden: hidden) { onScreen }
        }
        #expect(!exposes([], known: [], hidden: [1], onScreen: [1, 5]))
        #expect(exposes([7], known: [], hidden: [1], onScreen: []))
        #expect(exposes([], known: [7], hidden: [1, 7], onScreen: []))
        #expect(!exposes([7], known: [7], hidden: [1, 7], onScreen: [7]))
        #expect(!exposes([7], known: [7], hidden: [1], onScreen: [5]))
        #expect(exposes([7], known: [7], hidden: [1], onScreen: [5, 7]))
    }

    @Test func scalesLargeDisplaysIntoModelSpace() {
        let small = PilotScreenFeed.space(for: CGRect(x: 0, y: 0, width: 1512, height: 982))
        #expect(small == PilotSpace(origin: .zero, scale: 1))
        let large = PilotScreenFeed.space(for: CGRect(x: -3136, y: 100, width: 3136, height: 1764))
        #expect(large == PilotSpace(origin: CGPoint(x: -3136, y: 100), scale: 0.5))
        #expect(
            large.toModel(CGRect(x: -3036, y: 200, width: 200, height: 40))
                == CGRect(x: 50, y: 50, width: 100, height: 20))
    }
}
