import AppKit
import CoreText
import DrakkarCore

/// A background behind part of a line: a changed word or a search hit; the text on it keeps its colour.
package struct LineHighlight: Sendable, Hashable {
    /// What the highlight marks, which sets its colours.
    package enum Style: Sendable, Hashable {
        case addedWord
        case removedWord
        /// A changed word of a change waiting in Merge….
        case changeWord
        /// A changed word of a conflict waiting in Merge….
        case conflictWord
        case searchMatch
        case currentSearchMatch
        /// Text picked with the mouse inside a row.
        case selection

        var fill: NSColor {
            switch self {
            case .addedWord: Theme.Color.diffAddWord.nsColor
            case .removedWord: Theme.Color.diffDelWord.nsColor
            case .changeWord: Theme.Color.mergeChangeWord.nsColor
            case .conflictWord: Theme.Color.mergeConflictWord.nsColor
            case .searchMatch: Theme.Color.searchMatch.nsColor
            case .currentSearchMatch: Theme.Color.searchMatchCurrent.nsColor
            case .selection: Theme.Color.diffSelection.nsColor
            }
        }
    }

    /// UTF-16 offsets in the line.
    package var range: Range<Int>
    package var style: Style

    package init(range: Range<Int>, style: Style) {
        self.range = range
        self.style = style
    }

    var fill: NSColor { style.fill }
}

/// Draws one line of code: syntax colours, word and search highlights, tabs as four columns.
///
/// Shared by the diff rows and any other code view that wants the same look (the commit
/// diff, the editor's comparison with the agent's version).
package struct DiffLineRenderer {
    private let font: NSFont
    private let paragraph: NSParagraphStyle

    /// Creates a renderer for a monospaced font.
    package init(font: NSFont, advance: CGFloat) {
        self.font = font
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = []
        paragraph.defaultTabInterval = advance * 4
        self.paragraph = paragraph
    }

    /// A prepared line, ready to draw many times.
    package struct Line {
        let ctLine: CTLine
        let highlights: [(rect: CGRect, color: NSColor)]
        let length: Int

        /// Width of the text in points.
        package var width: CGFloat {
            CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
        }

        /// The UTF-16 offset of the caret position nearest to `x` points from the text's left edge.
        package func characterIndex(at x: CGFloat) -> Int {
            let index = CTLineGetStringIndexForPosition(ctLine, CGPoint(x: x, y: 0))
            return index == kCFNotFound ? (x <= 0 ? 0 : length) : min(max(index, 0), length)
        }

        /// Left and right edges of the UTF-16 offsets `range`, in points from the text's left edge.
        package func offsets(of range: Range<Int>) -> Range<CGFloat> {
            let lower = min(max(range.lowerBound, 0), length)
            let upper = min(max(range.upperBound, lower), length)
            let start = CTLineGetOffsetForStringIndex(ctLine, lower, nil)
            let end = CTLineGetOffsetForStringIndex(ctLine, upper, nil)
            return start..<max(start, end)
        }
    }

    /// Prepares `text` with its colours and highlights.
    ///
    /// - Parameters:
    ///   - text: The line without its terminator.
    ///   - color: Colour of code outside syntax tokens.
    ///   - tokens: Syntax colours, ranges relative to the line.
    ///   - highlights: Backgrounds, drawn in order; later ones win where they overlap.
    /// - Returns: The line with its glyphs laid out.
    package func line(
        _ text: String,
        color: NSColor,
        tokens: [SyntaxToken],
        highlights: [LineHighlight]
    ) -> Line {
        let string = NSMutableAttributedString(
            string: text,
            attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        )
        let length = string.length
        for token in tokens {
            guard let range = Self.clamp(token.range, to: length) else { continue }
            SyntaxAttributes.add(token, to: string, range: range)
        }
        let ctLine = CTLineCreateWithAttributedString(string)
        let rects = highlights.compactMap { highlight -> (CGRect, NSColor)? in
            guard let range = Self.clamp(highlight.range, to: length) else { return nil }
            let start = CTLineGetOffsetForStringIndex(ctLine, range.location, nil)
            let end = CTLineGetOffsetForStringIndex(ctLine, range.location + range.length, nil)
            return (CGRect(x: start, y: 0, width: end - start, height: 0), highlight.fill)
        }
        return Line(ctLine: ctLine, highlights: rects, length: length)
    }

    /// Draws a prepared line into a flipped context.
    ///
    /// - Parameters:
    ///   - line: The prepared line.
    ///   - x: Left edge of the text.
    ///   - rowTop: Top of the row.
    ///   - baseline: Distance from the row top to the baseline; highlights cover the font's
    ///     ascender and descender around it.
    ///   - context: A context whose y axis points down.
    package func draw(
        _ line: Line,
        x: CGFloat,
        rowTop: CGFloat,
        baseline: CGFloat,
        in context: CGContext
    ) {
        let bandTop = rowTop + baseline - font.ascender
        let bandHeight = font.ascender - font.descender
        for highlight in line.highlights {
            context.setFillColor(highlight.color.cgColor)
            context.fill(
                CGRect(x: x + highlight.rect.minX, y: bandTop, width: highlight.rect.width, height: bandHeight)
            )
        }
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: rowTop + baseline)
        CTLineDraw(line.ctLine, context)
        context.restoreGState()
    }

    private static func clamp(_ range: Range<Int>, to length: Int) -> NSRange? {
        let lower = min(max(range.lowerBound, 0), length)
        let upper = min(max(range.upperBound, lower), length)
        return upper > lower ? NSRange(location: lower, length: upper - lower) : nil
    }
}
