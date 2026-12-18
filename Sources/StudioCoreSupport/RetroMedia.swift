import CoreGraphics
import Foundation
import GameController
import RetroBridge

public enum RetroMedia {
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()

    public static func image(from frame: RBFrame) -> CGImage? {
        guard let pixels = frame.pixels, frame.width > 0, frame.height > 0,
              frame.stride >= Int(frame.width) * 4 else { return nil }
        let data = Data(bytes: pixels, count: Int(frame.height) * frame.stride)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: Int(frame.width), height: Int(frame.height),
                       bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: frame.stride,
                       space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    public static func stackedDSScreens(_ image: CGImage) -> (top: CGImage, touch: CGImage)? {
        guard (256...1024).contains(image.width), image.width.isMultiple(of: 256),
              image.height == image.width / 256 * 384 else { return nil }
        let height = image.height / 2
        guard let top = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: height)),
              let touch = image.cropping(to: CGRect(x: 0, y: height, width: image.width, height: height)) else {
            return nil
        }
        return (top, touch)
    }

    public static func buttons(from controller: GCExtendedGamepad?) -> UInt16 {
        guard let controller else { return 0 }
        var result: UInt16 = 0
        let ports = [
            controller.buttonB, controller.buttonY, controller.buttonOptions, controller.buttonMenu,
            controller.dpad.up, controller.dpad.down, controller.dpad.left, controller.dpad.right,
            controller.buttonA, controller.buttonX, controller.leftShoulder, controller.rightShoulder,
        ]
        for (index, button) in ports.enumerated() where button?.isPressed == true {
            result |= 1 << index
        }
        if controller.leftThumbstick.yAxis.value > 0.4 { result |= 1 << 4 }
        if controller.leftThumbstick.yAxis.value < -0.4 { result |= 1 << 5 }
        if controller.leftThumbstick.xAxis.value < -0.4 { result |= 1 << 6 }
        if controller.leftThumbstick.xAxis.value > 0.4 { result |= 1 << 7 }
        return result
    }
}
