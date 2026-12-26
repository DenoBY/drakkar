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
        case inactiveSelection

        var fill: NSColor {
            switch self {
            case .addedWord: Theme.Color.diffAddWord.nsColor
            case .removedWord: Theme.Color.diffDelWord.nsColor
            case .changeWord: Theme.Color.mergeChangeWord.nsColor
            case .conflictWord: Theme.Color.mergeConflictWord.nsColor
            case .searchMatch: Theme.Color.searchMatch.nsColor
            case .currentSearchMatch: Theme.Color.searchMatchCurrent.nsColor
            case .selection: Theme.Color.diffSelection.nsColor
            case .inactiveSelection: Theme.Color.surfaceSelected.nsColor
            }
        }

        /// Whether it fills the whole row, so a changed word reads as one block with its line's fill; search hits
        /// and picked text keep to the font's height.
        var fillsRow: Bool {
            switch self {
            case .addedWord, .removedWord, .changeWord, .conflictWord: true
            case .searchMatch, .currentSearchMatch, .selection, .inactiveSelection: false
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
/// diff, Merge…).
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

    /// A highlight laid out on a prepared line: its left and right edges and how it fills.
    struct Fill {
        let span: Range<CGFloat>
        let color: NSColor
        let fillsRow: Bool
    }

    /// A prepared line, ready to draw many times.
    package struct Line {
        let ctLine: CTLine
        let highlights: [Fill]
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
    ///   - link: The ⌘-hover link, in the link colour over the syntax colours.
    /// - Returns: The line with its glyphs laid out.
    package func line(
        _ text: String,
        color: NSColor,
        tokens: [SyntaxToken],
        highlights: [LineHighlight],
        link: Range<Int>? = nil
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
        if let link, let range = Self.clamp(link, to: length) {
            string.addAttribute(.foregroundColor, value: Theme.Color.codeLink.nsColor, range: range)
        }
        let ctLine = CTLineCreateWithAttributedString(string)
        let fills = highlights.compactMap { highlight -> Fill? in
            guard let range = Self.clamp(highlight.range, to: length) else { return nil }
            let start = CTLineGetOffsetForStringIndex(ctLine, range.location, nil)
            let end = CTLineGetOffsetForStringIndex(ctLine, range.location + range.length, nil)
            return Fill(span: start..<max(start, end), color: highlight.fill, fillsRow: highlight.style.fillsRow)
        }
        return Line(ctLine: ctLine, highlights: fills, length: length)
    }

    /// Draws a prepared line into a flipped context.
    ///
    /// - Parameters:
    ///   - line: The prepared line.
    ///   - x: Left edge of the text.
    ///   - row: Top and bottom of the row, which changed words fill.
    ///   - baseline: Distance from the row top to the baseline; search hits and picked text cover the font's
    ///     ascender and descender around it.
    ///   - context: A context whose y axis points down.
    package func draw(
        _ line: Line,
        x: CGFloat,
        row: Range<CGFloat>,
        baseline: CGFloat,
        in context: CGContext
    ) {
        let rowTop = row.lowerBound
        let band = (rowTop + baseline - font.ascender)..<(rowTop + baseline - font.descender)
        for highlight in line.highlights {
            context.setFillColor(highlight.color.cgColor)
            let span = highlight.fillsRow ? row : band
            let width = highlight.span.upperBound - highlight.span.lowerBound
            context.fill(
                CGRect(
                    x: x + highlight.span.lowerBound,
                    y: span.lowerBound,
                    width: width,
                    height: span.upperBound - span.lowerBound
                )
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
