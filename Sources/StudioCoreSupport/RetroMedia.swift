import CoreGraphics
import Foundation
import RetroBridge

public enum RetroMedia {
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()

    public struct Raster: Sendable {
        public let image: CGImage
        public let pixels: Data
    }

    public static func image(from frame: RBFrame) -> CGImage? {
        raster(from: frame)?.image
    }

    public static func raster(from frame: RBFrame) -> Raster? {
        guard let pixels = frame.pixels, frame.width > 0, frame.height > 0,
              frame.stride >= Int(frame.width) * 4 else { return nil }
        let (byteCount, overflow) = Int(frame.height).multipliedReportingOverflow(by: frame.stride)
        guard !overflow else { return nil }
        let storage = NSData(bytes: pixels, length: byteCount)
        return raster(storage: storage, width: Int(frame.width), height: Int(frame.height), stride: frame.stride)
    }

    public static func raster(rgba: Data, width: Int, height: Int, stride: Int) -> Raster? {
        let (rowBytes, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        let (byteCount, frameOverflow) = height.multipliedReportingOverflow(by: stride)
        guard width > 0, height > 0, !rowOverflow, !frameOverflow, stride >= rowBytes, rgba.count >= byteCount else { return nil }
        return raster(storage: rgba as NSData, width: width, height: height, stride: stride)
    }

    private static func raster(storage: NSData, width: Int, height: Int, stride: Int) -> Raster? {
        guard let provider = CGDataProvider(data: storage as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                                  space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        return Raster(image: image, pixels: Data(referencing: storage))
    }

    public static func stackedDSScreens(_ image: CGImage) -> (top: CGImage, touch: CGImage)? {
        guard let bounds = stackedDSBounds(width: image.width, height: image.height),
              let top = image.cropping(to: bounds.top), let touch = image.cropping(to: bounds.touch) else {
            return nil
        }
        return (top, touch)
    }

    public static func stackedDSBounds(width: Int, height: Int) -> (top: CGRect, touch: CGRect)? {
        guard (256...1024).contains(width), width.isMultiple(of: 256), height == width / 256 * 384 else { return nil }
        let screenHeight = height / 2
        return (CGRect(x: 0, y: 0, width: width, height: screenHeight),
                CGRect(x: 0, y: screenHeight, width: width, height: screenHeight))
    }

    public static func stackedThreeDSScreens(_ image: CGImage) -> (top: CGImage, touch: CGImage)? {
        guard let screens = stackedThreeDSBounds(width: image.width, height: image.height),
              let top = image.cropping(to: screens.top), let touch = image.cropping(to: screens.touch) else { return nil }
        return (top, touch)
    }

    public static func stackedThreeDSBounds(width: Int, height: Int) -> (top: CGRect, touch: CGRect)? {
        let scale = height / 480
        guard scale > 0, height == 480 * scale, width == 400 * scale || width == 800 * scale else { return nil }
        let screenHeight = height / 2
        let touchWidth = 320 * scale
        return (CGRect(x: 0, y: 0, width: width, height: screenHeight),
                CGRect(x: (width - touchWidth) / 2, y: screenHeight, width: touchWidth, height: screenHeight))
    }
}
