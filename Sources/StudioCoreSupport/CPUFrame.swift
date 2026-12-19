import CoreGraphics

/// A full CoreGraphics picture and its display panes, prepared before reaching the view.
public struct CPUFrame: Sendable {
    public enum Layout: Sendable {
        case single, stackedDS, stackedThreeDS
        case sideBySide(width: Int, height: Int)
    }

    public let full: CGImage
    public let top: CGImage?
    public let touch: CGImage?

    public init(_ full: CGImage, layout: Layout) {
        let panes: (top: CGImage, touch: CGImage)?
        switch layout {
        case .single:
            panes = nil
        case .stackedDS:
            panes = RetroMedia.stackedDSScreens(full)
        case .stackedThreeDS:
            panes = RetroMedia.stackedThreeDSScreens(full)
        case .sideBySide(let width, let height):
            if full.height == height, full.width.isMultiple(of: 2), full.width / 2 == width,
               let first = full.cropping(to: CGRect(x: 0, y: 0, width: width, height: height)),
               let second = full.cropping(to: CGRect(x: width, y: 0, width: width, height: height)) {
                panes = (first, second)
            } else {
                panes = nil
            }
        }
        self.full = full
        top = panes?.top
        touch = panes?.touch
    }
}
