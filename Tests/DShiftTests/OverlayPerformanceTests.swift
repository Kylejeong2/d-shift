import AppKit
import Testing

@testable import DShift

@MainActor
struct OverlayPerformanceTests {
    @Test func captureContextReturnsBothResults() async {
        let result = await OverlayTool.captureContext(
            captureTree: { "tree-data" },
            captureScreenshot: { Data([0xFF, 0xD8]) }
        )

        #expect(result.context == "tree-data")
        #expect(result.screenshot == Data([0xFF, 0xD8]))
    }

    @Test func captureContextHandlesNilScreenshot() async {
        let result = await OverlayTool.captureContext(
            captureTree: { "tree-only" },
            captureScreenshot: { nil as Data? }
        )

        #expect(result.context == "tree-only")
        #expect(result.screenshot == nil)
    }

    @Test func captureContextRunsConcurrentlyFasterThanSequential() async {
        let workDuration: UInt64 = 150_000_000
        var activeCount = 0
        var maxConcurrent = 0

        let result = await OverlayTool.captureContext(
            captureTree: {
                activeCount += 1
                maxConcurrent = max(maxConcurrent, activeCount)
                defer { activeCount -= 1 }
                try? await Task.sleep(nanoseconds: workDuration)
                return "tree"
            },
            captureScreenshot: {
                activeCount += 1
                maxConcurrent = max(maxConcurrent, activeCount)
                defer { activeCount -= 1 }
                try? await Task.sleep(nanoseconds: workDuration)
                return Data([1, 2, 3])
            }
        )

        let sequentialEstimate = result.treeTime + result.screenshotTime
        let speedup = sequentialEstimate / max(result.totalTime, 0.001)
        print(
            String(
                format:
                    "[OverlayBenchmark] tree=%.3fs screenshot=%.3fs total=%.3fs speedup=%.2fx",
                result.treeTime, result.screenshotTime, result.totalTime, speedup
            )
        )

        #expect(result.context == "tree")
        #expect(result.screenshot == Data([1, 2, 3]))
        #expect(maxConcurrent == 2)
    }

    @Test func overlayPageDoesNotUnconditionallyPollAndDeduplicatesHitAreas() {
        let html = OverlayController.page

        #expect(html.contains("window.startHitAreaPolling"))
        #expect(html.contains("window.stopHitAreaPolling"))
        #expect(!html.contains("\n  setInterval("))
        #expect(html.contains("lastHitAreasJSON"))
    }

    @Test func overlayControllerDismissClearsHitAreasAndStopsRouting() {
        let controller = OverlayController()
        controller.dismiss(reason: "test")

        #expect(controller.interactiveAreas.isEmpty)
        #expect(!controller.isMouseRoutingActive)
        #expect(controller.ignoresMouseEvents)
    }

    @Test func screenshotNoteFormatsCoordinateMapping() {
        let fallback = OverlayTool.screenshotNote(image: nil, window: CGRect(x: 100, y: 50, width: 400, height: 300))
        #expect(fallback == "No screenshot available; work from the accessibility tree.")

        let missingWindow = OverlayTool.screenshotNote(
            image: NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 600, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            window: nil
        )
        #expect(missingWindow == "No screenshot available; work from the accessibility tree.")

        let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 600, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        let note = OverlayTool.screenshotNote(image: image, window: CGRect(x: 100, y: 50, width: 400, height: 300))
        #expect(note.contains("800x600 pixels"))
        #expect(note.contains("(100 + px / 2.000, 50 + py / 2.000)"))
    }
}
