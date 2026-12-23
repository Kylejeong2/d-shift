import ApplicationServices
import CoreGraphics
import Darwin
import Testing

@testable import DShift

struct AXSnapshotTests {
    @Test func deduplicatesTextsPreservingOrder() {
        #expect(AXSnapshot.deduplicateTexts(["Save", "Save", "Submit", "Save", "OK"]) == ["Save", "Submit", "OK"])
        #expect(AXSnapshot.deduplicateTexts([]) == [])
        #expect(AXSnapshot.deduplicateTexts(["Only"]) == ["Only"])
    }

    @Test func formatsLinesWithDedupTruncationNewlinesAndFocus() {
        let line = AXSnapshot.formatLine(
            role: "AXButton",
            texts: ["Submit", "Submit", "Line 1\nLine 2"],
            depth: 2,
            frame: CGRect(x: 10, y: 20, width: 100, height: 30),
            includeFrames: true,
            isFocused: true
        )
        #expect(line == "    Button \"Submit\" \"Line 1 Line 2\" [10,20 100x30]  <- FOCUSED")

        let longText = String(repeating: "a", count: 600)
        let truncated = AXSnapshot.formatLine(role: "AXStaticText", texts: [longText], depth: 0)
        #expect(truncated == "StaticText \"\(String(repeating: "a", count: 500))\"")
    }

    @Test func skipsEmptyStructuralContainersUnlessFocused() {
        for role in ["AXGroup", "AXUnknown", "AXSplitGroup", "AXScrollArea", "AXLayoutArea"] {
            #expect(AXSnapshot.formatLine(role: role, texts: [], depth: 1, isFocused: false) == nil)
            #expect(AXSnapshot.formatLine(role: role, texts: [], depth: 1, isFocused: true) != nil)
            #expect(AXSnapshot.formatLine(role: role, texts: ["Label"], depth: 1, isFocused: false) != nil)
        }
        #expect(AXSnapshot.formatLine(role: "AXButton", texts: [], depth: 0, isFocused: false) == "Button")
    }

    @Test func formatsNormalAndOffscreenFrames() {
        #expect(AXSnapshot.formatFrame(nil) == "")
        #expect(AXSnapshot.formatFrame(CGRect(x: 12.8, y: 34.2, width: 200.9, height: 80.1)) == " [12,34 200x80]")
        #expect(AXSnapshot.formatFrame(CGRect(x: 0, y: 0, width: 1, height: 50)) == " [offscreen]")
        #expect(AXSnapshot.formatFrame(CGRect(x: 0, y: 0, width: 50, height: 0.5)) == " [offscreen]")
    }

    @Test func parsesBatchedAttributesIncludingAXErrors() throws {
        var axErr = AXError.attributeUnsupported
        let errorValue = try #require(AXValueCreate(.axError, &axErr))
        var point = CGPoint(x: 15, y: 25)
        var size = CGSize(width: 120, height: 44)
        let posValue = try #require(AXValueCreate(.cgPoint, &point))
        let sizeValue = try #require(AXValueCreate(.cgSize, &size))
        let child = AXUIElementCreateApplication(getpid())

        let values: [AnyObject] = [
            "AXTextField" as CFString,
            "  Username  " as CFString,
            errorValue,
            "Enter name" as CFString,
            "   \n  " as CFString,
            [child] as CFArray,
            posValue,
            sizeValue,
        ]
        let parsed = AXSnapshot.parseNodeAttributes(values, includeFrames: true)
        #expect(parsed.role == "AXTextField")
        #expect(parsed.texts == ["Username", "Enter name"])
        #expect(parsed.children.count == 1)
        #expect(parsed.frame == CGRect(x: 15, y: 25, width: 120, height: 44))

        let parsedWithoutFrames = AXSnapshot.parseNodeAttributes(values, includeFrames: false)
        #expect(parsedWithoutFrames.frame == nil)

        let allErrors: [AnyObject] = Array(repeating: errorValue, count: 8)
        let fallback = AXSnapshot.parseNodeAttributes(allErrors, includeFrames: true)
        #expect(fallback.role == "AXUnknown")
        #expect(fallback.texts.isEmpty)
        #expect(fallback.children.isEmpty)
        #expect(fallback.frame == nil)

        let empty = AXSnapshot.parseNodeAttributes([], includeFrames: true)
        #expect(empty.role == "AXUnknown")
        #expect(empty.texts.isEmpty)
        #expect(empty.children.isEmpty)
        #expect(empty.frame == nil)
    }
}
