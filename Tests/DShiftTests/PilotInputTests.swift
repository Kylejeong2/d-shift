import Carbon.HIToolbox
import CoreGraphics
import Testing

@testable import DShift

struct PilotInputTests {
    @Test func parsesCombosAndAliases() throws {
        let combo = try PilotKeyCombo("cmd+shift+t")
        #expect(combo.key == "t")
        #expect(combo.keyCode == CGKeyCode(kVK_ANSI_T))
        #expect(combo.flags == [.maskCommand, .maskShift])

        #expect(try PilotKeyCombo(" Command + Enter ") == PilotKeyCombo("cmd+return"))
        #expect(try PilotKeyCombo("option+backspace") == PilotKeyCombo("alt+delete"))
        #expect(try PilotKeyCombo("Page_Down") == PilotKeyCombo("pagedown"))
        #expect(try PilotKeyCombo("esc").keyCode == CGKeyCode(kVK_Escape))
        #expect(try PilotKeyCombo("left").keyCode == CGKeyCode(kVK_LeftArrow))
        #expect(try PilotKeyCombo("return").flags == [])
    }

    @Test func parsesPlusAndShiftedSymbols() throws {
        #expect(try PilotKeyCombo("cmd++") == PilotKeyCombo("cmd+shift+="))
        #expect(try PilotKeyCombo("+") == PilotKeyCombo("shift+="))
        #expect(try PilotKeyCombo("cmd+plus") == PilotKeyCombo("cmd++"))
        #expect(try PilotKeyCombo("?") == PilotKeyCombo("shift+/"))
        #expect(try PilotKeyCombo("cmd+-").keyCode == CGKeyCode(kVK_ANSI_Minus))
    }

    @Test(arguments: ["", " ", "cmd", "cmd+", "cmd+shift", "hyper+a", "cmd+banana", "a+b", "f99"])
    func rejectsUnknownKeys(keys: String) {
        let error = #expect(throws: PilotError.self) { try PilotKeyCombo(keys) }
        guard case .invalidAction = error else {
            Issue.record("expected invalidAction")
            return
        }
    }

    @Test func chunksTextWithoutSplittingSurrogatePairs() {
        let samples = [
            "", "short", String(repeating: "a", count: 20), String(repeating: "b", count: 41),
            String(repeating: "a", count: 19) + "😀 done", String(repeating: "👩‍👩‍👧‍👦", count: 7), "é日本語",
        ]
        for sample in samples {
            let chunks = PilotHands.chunks(of: sample)
            #expect(chunks.joined() == sample)
            for chunk in chunks {
                #expect((1...20).contains(chunk.utf16.count))
                #expect(!chunk.unicodeScalars.contains("\u{FFFD}"))
            }
        }
        #expect(PilotHands.chunks(of: samples[4]).first == String(repeating: "a", count: 19))
    }

    @Test func typesNewlinesAndTabsAsKeys() {
        #expect(
            PilotHands.keystrokes(for: "a\tb\r\nc\n")
                == [.text("a"), .key("tab"), .text("b"), .key("return"), .text("c"), .key("return")])
        #expect(PilotHands.keystrokes(for: "") == [])
    }

    @Test(arguments: ["user\tsecret", "text\t ", "\t\t", "a\t\n", "\u{7F}", "a\u{8}", "\u{19}", "\u{F728}"])
    func rejectsTextThatLeavesTheField(text: String) {
        let error = #expect(throws: PilotError.self) { try PilotHands.validate(text) }
        guard case .invalidAction = error else {
            Issue.record("expected invalidAction")
            return
        }
    }

    @Test(arguments: ["", "user\t", "a\nb", "a\r\n", "héllo 👋 wörld", "👩‍👩‍👧‍👦", "日本語"])
    func acceptsOrdinaryText(text: String) throws {
        try PilotHands.validate(text)
    }

    @Test func fallsBackToTypingOnlyInEntryFields() {
        #expect(PilotMac.canType("Ada Lovelace", into: "AXTextField"))
        #expect(PilotMac.canType("", into: "AXTextArea"))
        #expect(!PilotMac.canType("a b", into: "AXButton"))
        #expect(!PilotMac.canType("a", into: "AXCheckBox"))
        #expect(!PilotMac.canType("a\tb", into: "AXTextField"))
        #expect(!PilotMac.canType("a\n", into: "AXTextArea"))
    }

    @Test func settlesOnQuietScreenWithinLimits() {
        func settled(_ elapsed: Int, _ sinceChange: Int?) -> Bool {
            PilotMac.hasSettled(
                elapsed: .milliseconds(elapsed), sinceChange: sinceChange.map { .milliseconds($0) })
        }
        #expect(!settled(29, 5000))
        #expect(settled(30, 80))
        #expect(!settled(300, 79))
        #expect(settled(600, 0))
        #expect(!settled(100, nil))
        #expect(settled(120, nil))
    }
}
