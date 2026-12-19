import AppKit
import Foundation

struct GameBoyPrint: Identifiable {
    let id: UUID
    let image: CGImage

    func writePNG(to url: URL) throws {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw StudioError("无法生成打印图像。")
        }
        let accessible = url.startAccessingSecurityScopedResource()
        defer { if accessible { url.stopAccessingSecurityScopedResource() } }
        try png.write(to: url, options: .atomic)
    }
}

struct GameBoyPrinterPaper {
    private static let width = 160
    private static let pageRows = 4096
    private static let pageLimit = 24

    private var openPage: Data?

    mutating func finishPage() {
        openPage = nil
    }

    mutating func append(_ rows: Data, top: Int, bottom: Int, to pages: [GameBoyPrint]) -> [GameBoyPrint]? {
        let width = Self.width
        let stripSize = rows.count + (top + bottom) * width
        let previousPage: GameBoyPrint?
        var paper: Data
        if let openPage, let last = pages.last, top == 0, openPage.count + stripSize <= Self.pageRows * width {
            previousPage = last
            paper = openPage
        } else {
            previousPage = nil
            paper = Data()
        }
        paper.append(Data(repeating: 255, count: top * width))
        paper.append(rows)
        paper.append(Data(repeating: 255, count: bottom * width))
        guard let provider = CGDataProvider(data: paper as CFData),
              let image = CGImage(width: width, height: paper.count / width, bitsPerComponent: 8,
                                  bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            return nil
        }
        openPage = bottom == 0 ? paper : nil
        let print = GameBoyPrint(id: previousPage?.id ?? UUID(), image: image)
        var updated = pages
        if previousPage != nil {
            updated[updated.count - 1] = print
        } else {
            if updated.count == Self.pageLimit { updated.removeFirst() }
            updated.append(print)
        }
        return updated
    }
}
