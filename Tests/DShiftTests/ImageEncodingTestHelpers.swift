import AppKit
import CoreGraphics
import ImageIO

@testable import DShift

enum ImageEncodingTestHelpers {
    struct EncodedInfo {
        let byteCount: Int
        let prefix: [UInt8]
        let decodedWidth: Int
        let decodedHeight: Int
    }

    static func makeTestCGImage(width: Int, height: Int) -> CGImage {
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<height {
            let rowOffset = y * bytesPerRow
            let gy = UInt8((y * 255) / max(height - 1, 1))
            for x in 0..<width {
                let offset = rowOffset + x * 4
                let gx = UInt8((x * 255) / max(width - 1, 1))
                let pattern = UInt8(((x &* 13) ^ (y &* 29)) & 0x3F)
                pixels[offset] = gx &+ pattern
                pixels[offset + 1] = gy
                pixels[offset + 2] = (gx ^ gy) &+ pattern
                pixels[offset + 3] = 255
            }
        }
        let data = Data(pixels)
        let provider = CGDataProvider(data: data as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!
    }

    static func encodeCGImageAsJPEG(width: Int, height: Int, quality: CGFloat = 0.85) -> EncodedInfo? {
        let cgImage = makeTestCGImage(width: width, height: height)
        guard let data = ImageEncoding.jpeg(from: cgImage, quality: quality) else { return nil }
        return inspect(data)
    }

    static func encodeCGImageAsPNG(width: Int, height: Int) -> EncodedInfo? {
        let cgImage = makeTestCGImage(width: width, height: height)
        guard let data = ImageEncoding.png(from: cgImage) else { return nil }
        return inspect(data)
    }

    static func encodeNSImageAsJPEG(pixelWidth: Int, pixelHeight: Int, quality: CGFloat = 0.85) -> EncodedInfo? {
        let cgImage = makeTestCGImage(width: pixelWidth, height: pixelHeight)
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: pixelWidth / 2, height: pixelHeight / 2))
        guard let data = ImageEncoding.jpeg(from: nsImage, quality: quality) else { return nil }
        return inspect(data)
    }

    static func encodeNSImageAsPNG(pixelWidth: Int, pixelHeight: Int) -> EncodedInfo? {
        let cgImage = makeTestCGImage(width: pixelWidth, height: pixelHeight)
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: pixelWidth / 2, height: pixelHeight / 2))
        guard let data = ImageEncoding.png(from: nsImage) else { return nil }
        return inspect(data)
    }

    static func inspect(_ data: Data) -> EncodedInfo {
        let prefix = Array(data.prefix(4))
        var width = 0
        var height = 0
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
            let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        {
            width = cgImage.width
            height = cgImage.height
        }
        return EncodedInfo(byteCount: data.count, prefix: prefix, decodedWidth: width, decodedHeight: height)
    }
}
