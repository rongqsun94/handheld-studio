import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum SnapshotPreview {
    private static let pngEndChunk: [UInt8] = [0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]

    public static func encode(_ picture: CGImage) -> Data? {
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(result, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, picture, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return result as Data
    }

    /// Bounds restrict decoding to a single PNG and are checked before allocating a raster.
    public static func decode(_ data: Data, maximumWidth: Int? = nil, maximumHeight: Int? = nil) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        if maximumWidth != nil || maximumHeight != nil {
            // ImageIO can return an image from a truncated PNG, including one missing its end chunk.
            guard data.suffix(pngEndChunk.count).elementsEqual(pngEndChunk),
                  CGImageSourceGetType(source) as String? == UTType.png.identifier,
                  CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, width <= (maximumWidth ?? Int.max),
                  height > 0, height <= (maximumHeight ?? Int.max) else { return nil }
        }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
