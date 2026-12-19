import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import HandheldStudio

@Suite
struct GameBoyPrinterPaperTests {
    @Test
    func combinesGrayscaleStripsAndKeepsThePageIDUntilTheBottomMargin() throws {
        var paper = GameBoyPrinterPaper()
        let firstRows = rows(16, shade: 85)
        let secondRows = rows(16, shade: 170)
        let starting = try append(firstRows, top: 16, bottom: 0, to: [], using: &paper)
        let firstPage = try #require(starting.single)
        #expect(firstPage.image.height == 32)

        let completed = try append(secondRows, top: 0, bottom: 32, to: starting, using: &paper)
        let page = try #require(completed.single)
        #expect(page.id == firstPage.id)
        #expect(page.image.width == 160)
        #expect(page.image.height == 80)
        let pixels = try #require(page.image.dataProvider?.data)
        #expect((pixels as Data) == rows(16, shade: 255) + firstRows + secondRows + rows(32, shade: 255))

        let next = try append(firstRows, top: 0, bottom: 0, to: completed, using: &paper)
        #expect(next.count == 2)
        #expect(next.first?.id == firstPage.id)
        #expect(next.last?.id != firstPage.id)
    }

    @Test
    func pageRowLimitAllowsAnExactFitBeforeStartingTheNextPage() throws {
        var paper = GameBoyPrinterPaper()
        let strip = rows(2048, shade: 85)
        let starting = try append(strip, top: 0, bottom: 0, to: [], using: &paper)
        let full = try append(strip, top: 0, bottom: 0, to: starting, using: &paper)
        #expect(full.map(\.id) == starting.map(\.id))
        #expect(full.single?.image.height == 4096)

        let overflow = try append(rows(16, shade: 170), top: 0, bottom: 0, to: full, using: &paper)
        #expect(overflow.count == 2)
        #expect(overflow.first?.id == full.first?.id)
        #expect(overflow.last?.image.height == 16)
    }

    @Test
    func topMarginAndFinishingAPageStartNewPagesAndKeepOnlyTheNewest24() throws {
        var paper = GameBoyPrinterPaper()
        let stripe = rows(16, shade: 0)
        var pages = try append(stripe, top: 0, bottom: 0, to: [], using: &paper)
        pages = try append(stripe, top: 16, bottom: 0, to: pages, using: &paper)
        #expect(pages.count == 2)

        paper.finishPage()
        pages = try append(stripe, top: 0, bottom: 16, to: pages, using: &paper)
        #expect(pages.count == 3)
        var printed = pages.map(\.id)
        for _ in 0..<22 {
            pages = try append(stripe, top: 0, bottom: 16, to: pages, using: &paper)
            printed.append(try #require(pages.last?.id))
        }
        #expect(pages.map(\.id) == Array(printed.suffix(24)))
    }

    @Test
    func exportsAPrintAsADecodablePNG() throws {
        var paper = GameBoyPrinterPaper()
        let pages = try append(rows(16, shade: 0), top: 16, bottom: 32, to: [], using: &paper)
        let page = try #require(pages.single)
        let directory = FileManager.default.temporaryDirectory.appending(path: "gb-printer-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "Print.png")

        try page.writePNG(to: url)
        let png = try Data(contentsOf: url)
        #expect(png.prefix(8) == Data([137, 80, 78, 71, 13, 10, 26, 10]))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == page.image.width)
        #expect(image.height == page.image.height)
    }

    private func append(_ rows: Data, top: Int, bottom: Int, to pages: [GameBoyPrint],
                        using paper: inout GameBoyPrinterPaper) throws -> [GameBoyPrint] {
        let updated = paper.append(rows, top: top, bottom: bottom, to: pages)
        return try #require(updated)
    }

    private func rows(_ count: Int, shade: UInt8) -> Data {
        Data(repeating: shade, count: 160 * count)
    }
}

private extension Array where Element == GameBoyPrint {
    var single: Element? { count == 1 ? first : nil }
}
