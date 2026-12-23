import AppKit
import Testing

@testable import DShift

struct PilotStageTests {
    private let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let right = CGRect(x: 1440, y: -180, width: 1920, height: 1080)
    private let above = CGRect(x: -200, y: 900, width: 1600, height: 1000)
    private var layout: PilotScreenLayout { PilotScreenLayout(screens: [main, right, above]) }

    @Test func convertsTopLeftPointsOnEveryDisplay() {
        #expect(layout.toLocal(CGPoint(x: 10, y: 20), screen: main) == CGPoint(x: 10, y: 880))
        #expect(layout.toLocal(CGPoint(x: 1440, y: 0), screen: right) == CGPoint(x: 0, y: 1080))
        #expect(layout.toLocal(CGPoint(x: -200, y: -1000), screen: above) == CGPoint(x: 0, y: 1000))
    }

    @Test func convertsFramesByTheirBottomEdge() {
        let frame = CGRect(x: 1500, y: 100, width: 200, height: 50)
        #expect(layout.toAppKit(frame) == CGRect(x: 1500, y: 750, width: 200, height: 50))
        #expect(layout.toLocal(frame, screen: right) == CGRect(x: 60, y: 930, width: 200, height: 50))
    }

    @Test func picksTheDisplayHoldingTheFrame() {
        #expect(layout.screenIndex(for: CGRect(x: 100, y: 100, width: 50, height: 50)) == 0)
        #expect(layout.screenIndex(for: CGRect(x: 1430, y: 100, width: 200, height: 50)) == 1)
        #expect(layout.screenIndex(for: CGRect(x: 0, y: -500, width: 10, height: 10)) == 2)
        #expect(layout.screenIndex(for: CGRect(x: 9000, y: 9000, width: 10, height: 10)) == nil)
    }

    @Test func glideNeverExceedsItsLimit() {
        #expect(PilotScreenLayout.glideDuration(from: .zero, to: .zero) == 0)
        #expect(PilotScreenLayout.glideDuration(from: .zero, to: CGPoint(x: 100, y: 0)) < 0.12)
        #expect(PilotScreenLayout.glideDuration(from: .zero, to: CGPoint(x: 9000, y: 9000)) == 0.12)
    }

    @Test func arrowsAndLabelsStayOnTheDisplay() {
        let size = CGSize(width: 200, height: 40)
        for origin in [CGPoint(x: 0, y: 0), CGPoint(x: 1400, y: 860), CGPoint(x: 0, y: 860), CGPoint(x: 700, y: 400)] {
            let target = CGRect(origin: origin, size: CGSize(width: 40, height: 40))
            let arrow = PilotScreenLayout.arrow(to: target, in: main)
            #expect(main.contains(arrow.tail) && main.contains(arrow.tip))
            for above in [true, false] {
                let label = PilotScreenLayout.labelFrame(size: size, around: target, in: main, above: above)
                #expect(main.contains(label))
                #expect(!label.intersects(target))
            }
        }
    }

    @Test func approvalNeedsADeliberateFreshReturn() {
        func answer(
            _ keyCode: UInt16, flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false, elapsed: TimeInterval = 1,
            isReturnArmed: Bool = true
        ) -> Bool? {
            PilotApprovalKey.answer(
                keyCode: keyCode, flags: flags, isRepeat: isRepeat, elapsed: elapsed, isReturnArmed: isReturnArmed)
        }
        #expect(answer(36) == true)
        #expect(answer(76, flags: .numericPad) == true)
        #expect(answer(53, elapsed: 0) == false)
        #expect(answer(36, elapsed: 0.1) == nil)
        #expect(answer(36, isRepeat: true) == nil)
        #expect(answer(36, flags: .command) == nil)
        #expect(answer(0) == nil)
        #expect(answer(36, isReturnArmed: false) == nil)
        #expect(answer(53, isReturnArmed: false) == false)
    }

    @MainActor @Test func panelGrowsDownFromItsTopEdge() {
        let top = CGPoint(x: 720, y: 870)
        let small = PilotPanel.frame(hangingFrom: top, height: 80)
        let tall = PilotPanel.frame(hangingFrom: top, height: 180)
        #expect(small.maxY == 870 && tall.maxY == 870)
        #expect(small.midX == 720 && tall.midX == 720)
        #expect(tall.minY < small.minY)
    }

    @MainActor @Test func longSpeechKeepsTheNewestWholeWords() {
        #expect(PilotViewState.newestWords(of: "open my email") == "open my email")
        let long = "first " + String(repeating: "word ", count: 30) + "last"
        let shown = PilotViewState.newestWords(of: long)
        #expect(shown.hasPrefix("\u{2026}word") && shown.hasSuffix("last") && shown.count <= 81)
    }

    @MainActor @Test func statusFollowsTheRunAndDetailShowsTheReply() {
        let state = PilotViewState()
        #expect(state.status == "Microphone off")
        state.isListening = true
        #expect(state.status == "Listening" && state.detail.isEmpty)
        state.phase = .confirming("Press Send in Mail")
        #expect(state.status == "Waiting for your approval" && state.detail == "Press Send in Mail")
        state.phase = .finished("Your inbox is open.")
        #expect(state.status == "Done" && state.detail == "Your inbox is open.")
    }
}
