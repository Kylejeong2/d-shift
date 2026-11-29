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

    struct RetinaBenchmarkResult {
        let tiffBytes: Int
        let beforeJpegMs: Double
        let afterJpegMs: Double
        let bitmapRepJpegMs: Double
        let afterCGJpegMs: Double
        let beforePngMs: Double
        let afterPngMs: Double
        let afterJpegBytes: Int
        let afterPngBytes: Int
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

    static func measureMilliseconds(_ iterations: Int, _ body: () -> Void) -> Double {
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for _ in 0..<iterations {
                autoreleasepool {
                    body()
                }
            }
        }
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return (seconds * 1000.0) / Double(iterations)
    }

    static func runRetinaBenchmark(iterations: Int = 5) -> RetinaBenchmarkResult {
        let cgImage = makeTestCGImage(width: 2880, height: 1800)
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: 1440, height: 900))
        let tiffBytes = nsImage.tiffRepresentation?.count ?? 0

        let beforeJpegMs = measureMilliseconds(iterations) {
            if let tiff = nsImage.tiffRepresentation {
                _ = NSBitmapImageRep(data: tiff)?.representation(
                    using: .jpeg, properties: [.compressionFactor: 0.85])
            }
        }

        var afterJpegBytes = 0
        let afterJpegMs = measureMilliseconds(iterations) {
            if let jpeg = ImageEncoding.jpeg(from: nsImage, quality: 0.85) {
                afterJpegBytes = jpeg.count
            }
        }

        let bitmapRepJpegMs = measureMilliseconds(iterations) {
            _ = NSBitmapImageRep(cgImage: cgImage).representation(
                using: .jpeg, properties: [.compressionFactor: 0.8])
        }

        let afterCGJpegMs = measureMilliseconds(iterations) {
            _ = ImageEncoding.jpeg(from: cgImage, quality: 0.8)
        }

        let beforePngMs = measureMilliseconds(iterations) {
            if let tiff = nsImage.tiffRepresentation {
                _ = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            }
        }

        var afterPngBytes = 0
        let afterPngMs = measureMilliseconds(iterations) {
            if let png = ImageEncoding.png(from: nsImage) {
                afterPngBytes = png.count
            }
        }

        return RetinaBenchmarkResult(
            tiffBytes: tiffBytes,
            beforeJpegMs: beforeJpegMs,
            afterJpegMs: afterJpegMs,
            bitmapRepJpegMs: bitmapRepJpegMs,
            afterCGJpegMs: afterCGJpegMs,
            beforePngMs: beforePngMs,
            afterPngMs: afterPngMs,
            afterJpegBytes: afterJpegBytes,
            afterPngBytes: afterPngBytes
        )
    }
}
