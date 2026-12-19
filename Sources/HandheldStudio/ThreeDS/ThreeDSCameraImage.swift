import CoreGraphics
import Foundation
import ImageIO

enum ThreeDSCameraFraming: Double, CaseIterable, Identifiable, Sendable {
    case fit = 1
    case closer = 1.5
    case close = 2

    var id: Self { self }
    var title: String {
        switch self {
        case .fit: "适合画面"
        case .closer: "放大 1.5×"
        case .close: "放大 2×"
        }
    }
}

struct ThreeDSCameraImage: Sendable {
    static let width = 640
    static let height = 480
    static let stride = width * 4

    let name: String
    let preview: CGImage
    let pixels: Data
    let framing: ThreeDSCameraFraming
    private let source: CGImage

    static func read(_ url: URL) throws -> Self {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let unreadable = StudioError("无法读取这张相机图片。请选择本地图片文件。")
        guard url.isFileURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...32768).contains(width), (1...32768).contains(height), width * height <= 80_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1600,
              ] as CFDictionary) else { throw unreadable }
        return try Self(source: image, name: url.lastPathComponent, framing: .fit)
    }

    init(source: CGImage, name: String, framing: ThreeDSCameraFraming) throws {
        let width = Self.width
        let height = Self.height
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let format = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
        let scale = min(CGFloat(width - 48) / CGFloat(source.width), CGFloat(height - 48) / CGFloat(source.height)) * CGFloat(framing.rawValue)
        let drawnWidth = max(1, (CGFloat(source.width) * scale).rounded())
        let drawnHeight = max(1, (CGFloat(source.height) * scale).rounded())
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let placement = CGRect(x: ((CGFloat(width) - drawnWidth) / 2).rounded(),
                               y: ((CGFloat(height) - drawnHeight) / 2).rounded(),
                               width: drawnWidth, height: drawnHeight)
        var pixels = Data(count: height * Self.stride)
        let drawn = pixels.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: Self.stride, space: colorSpace,
                                          bitmapInfo: format.rawValue) else { return false }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(bounds)
            context.interpolationQuality = .none
            context.draw(source, in: placement)
            return true
        }
        guard drawn, let provider = CGDataProvider(data: pixels as CFData),
              let preview = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: Self.stride, space: colorSpace, bitmapInfo: format, provider: provider,
                                    decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw StudioError("无法生成 3DS 相机画面。")
        }
        self.source = source
        self.name = name
        self.preview = preview
        self.pixels = pixels
        self.framing = framing
    }

    func framed(_ framing: ThreeDSCameraFraming) throws -> Self {
        if self.framing == framing { return self }
        return try Self(source: source, name: name, framing: framing)
    }
}
