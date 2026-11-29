import Testing

@testable import DShift

struct ImageEncodingTests {
    @Test func encodesCGImageToJPEGWithValidHeaderAndDimensions() throws {
        let info = try #require(ImageEncodingTestHelpers.encodeCGImageAsJPEG(width: 320, height: 180, quality: 0.9))
        #expect(info.byteCount > 0)
        #expect(Array(info.prefix.prefix(3)) == [0xFF, 0xD8, 0xFF])
        #expect(info.decodedWidth == 320)
        #expect(info.decodedHeight == 180)
    }

    @Test func encodesCGImageToPNGWithValidHeaderAndDimensions() throws {
        let info = try #require(ImageEncodingTestHelpers.encodeCGImageAsPNG(width: 320, height: 180))
        #expect(info.byteCount > 0)
        #expect(info.prefix == [0x89, 0x50, 0x4E, 0x47])
        #expect(info.decodedWidth == 320)
        #expect(info.decodedHeight == 180)
    }

    @Test func encodesNSImageToJPEGPreservingRetinaPixelDimensions() throws {
        let info = try #require(
            ImageEncodingTestHelpers.encodeNSImageAsJPEG(pixelWidth: 640, pixelHeight: 360, quality: 0.85))
        #expect(info.byteCount > 0)
        #expect(Array(info.prefix.prefix(3)) == [0xFF, 0xD8, 0xFF])
        #expect(info.decodedWidth == 640)
        #expect(info.decodedHeight == 360)
    }

    @Test func encodesNSImageToPNGPreservingRetinaPixelDimensions() throws {
        let info = try #require(ImageEncodingTestHelpers.encodeNSImageAsPNG(pixelWidth: 640, pixelHeight: 360))
        #expect(info.byteCount > 0)
        #expect(info.prefix == [0x89, 0x50, 0x4E, 0x47])
        #expect(info.decodedWidth == 640)
        #expect(info.decodedHeight == 360)
    }

    @Test func directEncodingBeatsTiffRoundTripOnRetinaDisplay() {
        let result = ImageEncodingTestHelpers.runRetinaBenchmark()
        let jpegSpeedup = result.beforeJpegMs / result.afterJpegMs
        let pngSpeedup = result.beforePngMs / result.afterPngMs
        let cgJpegSpeedup = result.bitmapRepJpegMs / result.afterCGJpegMs
        print(
            """
            [RETINA 2880x1800 BENCHMARK]
              Eliminated TIFF intermediate: \(result.tiffBytes) bytes
              NSImage JPEG (0.85): BEFORE \(result.beforeJpegMs) ms vs AFTER \(result.afterJpegMs) ms (\(jpegSpeedup)x)
              NSImage PNG:         BEFORE \(result.beforePngMs) ms vs AFTER \(result.afterPngMs) ms (\(pngSpeedup)x)
              CGImage JPEG (0.80): BitmapRep \(result.bitmapRepJpegMs) ms vs Direct \(result.afterCGJpegMs) ms (\(cgJpegSpeedup)x)
            """)
        #expect(result.tiffBytes > 20_000_000)
        #expect(result.afterJpegBytes > 0)
        #expect(result.afterPngBytes > 0)
        #expect(result.afterJpegMs < result.beforeJpegMs)
        #expect(result.afterPngMs < result.beforePngMs)
    }
}
