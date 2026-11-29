import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Direct `CGImage` and `NSImage` encoding via `CGImageDestination`, avoiding intermediate uncompressed TIFF data.
enum ImageEncoding {
    static func jpeg(from cgImage: CGImage, quality: CGFloat = 0.85) -> Data? {
        encode(
            cgImage,
            type: UTType.jpeg.identifier as CFString,
            properties: [kCGImageDestinationLossyCompressionQuality: quality]
        )
    }

    static func png(from cgImage: CGImage) -> Data? {
        encode(cgImage, type: UTType.png.identifier as CFString, properties: nil)
    }

    static func jpeg(from image: NSImage, quality: CGFloat = 0.85) -> Data? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return jpeg(from: cgImage, quality: quality)
    }

    static func png(from image: NSImage) -> Data? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return png(from: cgImage)
    }

    private static func encode(_ cgImage: CGImage, type: CFString, properties: [CFString: Any]?) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary?)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
