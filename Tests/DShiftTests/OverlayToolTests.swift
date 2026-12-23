import AppKit
import Testing

@testable import DShift

@MainActor
struct OverlayToolTests {

    /// Each capture waits for the other to start, so this only finishes if they overlap.
    @Test func capturesTheTreeAndScreenshotAtTheSameTime() async {
        let (treeStarted, treeSignal) = AsyncStream<Void>.makeStream()
        let (shotStarted, shotSignal) = AsyncStream<Void>.makeStream()
        let result = await OverlayTool.captureContext(
            captureTree: {
                treeSignal.finish()
                for await _ in shotStarted {}
                return "tree"
            },
            captureScreenshot: { () -> Data? in
                shotSignal.finish()
                for await _ in treeStarted {}
                return nil
            })
        #expect(result.context == "tree")
        #expect(result.screenshot == nil)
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
