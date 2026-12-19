import CoreGraphics
import Foundation
import StudioCoreSupport

/// A retained presentation that can be read without accessing the live view model.
enum MacPresentedFrame: Sendable {
    case metal(MacMetalFrame)
    case software(SoftwareDisplayRaster, EmulationPerformance?)
    case image(CGImage)

    func read(in session: MacCoreSession) async throws -> CGImage? {
        switch self {
        case .metal:
            return try await session.command { copy(onCoreThread: $0) }
        case .software(let frame, let performance):
            return await Task.detached(priority: .userInitiated) {
                Self.copySoftware(frame, performance: performance)?.image
            }.value
        case .image(let image):
            return image
        }
    }

    func copy(onCoreThread core: OpaquePointer) -> CGImage? {
        switch self {
        case .metal(let frame): return frame.copyRaster(from: core)?.image
        case .software(let frame, let performance): return Self.copySoftware(frame, performance: performance)?.image
        case .image(let image): return image
        }
    }

    static func copySoftware(_ frame: SoftwareDisplayRaster, performance: EmulationPerformance?) -> RetroMedia.Raster? {
        let start = performance.map { _ in DispatchTime.now().uptimeNanoseconds }
        guard let raster = frame.copyForCPU() else { return nil }
        if let start {
            performance?.record(.presentationCopy, since: start)
            performance?.notePresentationCopy(bytes: raster.pixels.count)
        }
        return raster
    }
}

@MainActor
final class VideoFrame {
    private struct Bitmap {
        let picture: CPUFrame
        let pixels: Data?
    }

    let width: Int
    let height: Int
    let softwareRaster: SoftwareDisplayRaster?
    let softwareScreens: (top: CGRect, touch: CGRect)?
    private let ownedBitmap: Bitmap?
    private let performance: EmulationPerformance?
    private let softwareLayout: CPUFrame.Layout
    private lazy var copiedBitmap: Bitmap? = copySoftwareBitmap()

    var full: CGImage? { bitmap?.picture.full }
    var top: CGImage? { bitmap?.picture.top }
    var touch: CGImage? { bitmap?.picture.touch }
    var pixels: Data? { bitmap?.pixels }

    init(_ picture: CPUFrame, pixels: Data? = nil) {
        width = picture.full.width
        height = picture.full.height
        softwareRaster = nil
        softwareScreens = nil
        softwareLayout = .single
        ownedBitmap = Bitmap(picture: picture, pixels: pixels)
        performance = nil
    }

    init(software raster: SoftwareDisplayRaster, platform: Platform?, performance: EmulationPerformance?) {
        width = raster.anaglyph?.width ?? raster.width
        height = raster.anaglyph?.height ?? raster.height
        softwareRaster = raster
        softwareScreens = switch platform {
        case .ds: RetroMedia.stackedDSBounds(width: width, height: height)
        case .threeDS: RetroMedia.stackedThreeDSBounds(width: width, height: height)
        default: nil
        }
        softwareLayout = switch platform {
        case .ds: .stackedDS
        case .threeDS: .stackedThreeDS
        default: .single
        }
        ownedBitmap = nil
        self.performance = performance
    }

    private var bitmap: Bitmap? { ownedBitmap ?? copiedBitmap }

    private func copySoftwareBitmap() -> Bitmap? {
        guard let softwareRaster else { return nil }
        guard let copy = MacPresentedFrame.copySoftware(softwareRaster, performance: performance) else { return nil }
        return Bitmap(picture: CPUFrame(copy.image, layout: softwareLayout), pixels: copy.pixels)
    }
}
