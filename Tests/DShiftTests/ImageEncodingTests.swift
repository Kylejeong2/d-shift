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
}
