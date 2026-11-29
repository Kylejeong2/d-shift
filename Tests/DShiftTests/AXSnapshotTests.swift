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

    @Test func benchmarkDedupAndBatchedAXIPC() {
        let clock = ContinuousClock()
        let sampleNodes: [[String]] = (0..<3000).map { i in
            let title = "Button \(i)"
            return [title, title, "Description \(i % 50)", "Placeholder"]
        }

        let nsOrderedSetDuration = clock.measure {
            var count = 0
            for texts in sampleNodes {
                let unique = baselineNSOrderedSetDedup(texts)
                count += unique.count
            }
            #expect(count == 3000 * 3)
        }

        let pureSwiftDuration = clock.measure {
            var count = 0
            for texts in sampleNodes {
                let unique = AXSnapshot.deduplicateTexts(texts)
                count += unique.count
            }
            #expect(count == 3000 * 3)
        }

        let element = AXUIElementCreateApplication(getpid())
        let attributes: [String] = [
            kAXRoleAttribute,
            kAXTitleAttribute,
            kAXValueAttribute,
            kAXDescriptionAttribute,
            kAXPlaceholderValueAttribute,
            kAXChildrenAttribute,
        ]
        let cfAttributes = attributes as CFArray
        let iterations = 500

        let individualIPCDuration = clock.measure {
            var nonNilCount = 0
            for _ in 0..<iterations {
                for attr in attributes {
                    var result: CFTypeRef?
                    if AXUIElementCopyAttributeValue(element, attr as CFString, &result) == .success, result != nil {
                        nonNilCount += 1
                    }
                }
            }
            #expect(nonNilCount >= 0)
        }

        let batchedIPCDuration = clock.measure {
            var nonNilCount = 0
            for _ in 0..<iterations {
                var values: CFArray?
                if AXUIElementCopyMultipleAttributeValues(element, cfAttributes, [], &values) == .success,
                    let values
                {
                    nonNilCount += CFArrayGetCount(values)
                }
            }
            #expect(nonNilCount >= 0)
        }

        let nsMs = Self.milliseconds(nsOrderedSetDuration)
        let swiftMs = Self.milliseconds(pureSwiftDuration)
        let indMs = Self.milliseconds(individualIPCDuration)
        let batchMs = Self.milliseconds(batchedIPCDuration)

        print(
            "[BENCH] Dedup (3000 nodes): NSOrderedSet=\(Self.fmt(nsMs))ms vs PureSwift=\(Self.fmt(swiftMs))ms (\(Self.fmt(nsMs / max(swiftMs, 0.0001)))x)"
        )
        print(
            "[BENCH] AX IPC (500 iters, 6 attrs): Individual=\(Self.fmt(indMs))ms vs Batched=\(Self.fmt(batchMs))ms (\(Self.fmt(indMs / max(batchMs, 0.0001)))x)"
        )
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1e15
    }

    private static func fmt(_ value: Double) -> String {
        let rounded = (value * 1000).rounded() / 1000
        return "\(rounded)"
    }
}
