import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@Suite("Highlights behind a line of code")
@MainActor
struct DiffLineRendererTests {
    private let rowHeight: CGFloat = 24

    @Test("A changed word fills its row from top to bottom; a search hit keeps to the font's height")
    func wordFillsRow() throws {
        let word = try alpha(of: .conflictWord)
        let hit = try alpha(of: .searchMatch)
        let top = 1
        let middle = Int(rowHeight / 2)
        let bottom = Int(rowHeight) - 2
        #expect(word(top) > 0 && word(middle) > 0 && word(bottom) > 0)
        #expect(hit(middle) > 0)
        #expect(hit(top) == 0 && hit(bottom) == 0)
    }

    /// The alpha down the middle of the first word of a row drawn with one highlight of `style` on it, by pixel row.
    private func alpha(of style: LineHighlight.Style) throws -> (Int) -> UInt8 {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let renderer = DiffLineRenderer(font: font, advance: 7)
        let line = renderer.line(
            "word rest",
            color: .clear,
            tokens: [],
            highlights: [LineHighlight(range: 0..<4, style: style)]
        )
        let width = 80
        let height = Int(rowHeight)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        let baseline = ((rowHeight - (font.ascender - font.descender)) / 2 + font.ascender).rounded()
        renderer.draw(line, x: 0, row: 0..<rowHeight, baseline: baseline, in: context)
        let image = try #require(context.makeImage())
        let data = try #require(image.dataProvider?.data as Data?)
        let x = Int(line.offsets(of: 0..<4).upperBound / 2)
        let stride = image.bytesPerRow
        return { row in data[row * stride + x * 4 + 3] }
    }
}
