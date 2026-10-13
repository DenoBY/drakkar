import Foundation

/// Sizes the transcript is laid out with; the view fills them from the theme and the font.
nonisolated struct TranscriptGeometry: Equatable {
    var width: CGFloat
    /// Advance of one cell of the monospaced font.
    var charWidth: CGFloat
    var lineHeight: CGFloat
    /// Width of the column a `⏺` or `⎿` sits in; text levels step by it.
    var gutterWidth: CGFloat
    var paddingTop: CGFloat
    var paddingLeft: CGFloat
    var paddingRight: CGFloat
    var paddingBottom: CGFloat
    var itemGap: CGFloat
    var promptGap: CGFloat
    /// Space between the text and the edge of a prompt card, vertically and horizontally.
    var cardPadding: CGSize
    var cardMarginBottom: CGFloat
    /// `>` and the space after it.
    var cardMarkerWidth: CGFloat
    /// The time at the right edge of a card and the space before it.
    var cardTimeWidth: CGFloat

    var contentWidth: CGFloat { max(0, width - paddingLeft - paddingRight) }

    /// X of the text column at `level`, from the left edge of the view.
    func textX(level: Int) -> CGFloat {
        paddingLeft + CGFloat(level) * gutterWidth
    }

    /// Columns that fit in a row of text at `level`.
    func columns(level: Int) -> Int {
        Int((contentWidth - CGFloat(level) * gutterWidth) / charWidth)
    }

    var cardColumns: Int {
        Int((contentWidth - 2 * cardPadding.width - cardMarkerWidth - cardTimeWidth) / charWidth)
    }

    func gap(_ gap: TranscriptGap) -> CGFloat {
        switch gap {
        case .none: 0
        case .item: itemGap
        case .prompt: promptGap
        }
    }
}

/// One visual row: a slice of a logical line that fits the width.
nonisolated struct TranscriptRow: Equatable {
    /// Index in ``TranscriptBlockContent/lines``.
    var line: Int
    /// UTF-16 offsets of the slice in the line's text.
    var range: Range<Int>
    /// Top of the row from the top of its block.
    var y: CGFloat
    /// The first row of its line; it carries the gutter glyph.
    var isFirst: Bool
}

/// A block laid out for one width and fold state.
nonisolated struct TranscriptBlockLayout: Equatable {
    var rows: [TranscriptRow]
    var height: CGFloat
    /// The prompt card, from the top of the block; `nil` for other blocks.
    var card: ClosedRange<CGFloat>?

    static let empty = TranscriptBlockLayout(rows: [], height: 0, card: nil)

    /// Lays out `content` for `geometry`.
    ///
    /// - Parameters:
    ///   - isFirst: The first block of the transcript gets no gap above it.
    ///   - afterPrompt: The block follows a prompt card, whose bottom margin merges with the gap
    ///     above this block, as CSS margins do on the board.
    static func make(
        _ content: TranscriptBlockContent,
        expanded: Bool,
        isFirst: Bool,
        afterPrompt: Bool,
        geometry: TranscriptGeometry
    ) -> TranscriptBlockLayout {
        var rows: [TranscriptRow] = []
        switch content.kind {
        case .prompt:
            let top = isFirst ? 0 : geometry.promptGap
            var y = top + geometry.cardPadding.height
            let columns = geometry.cardColumns
            for (index, line) in content.lines.enumerated() {
                for (number, range) in TranscriptWrap.rows(line.text, first: columns, rest: columns).enumerated() {
                    rows.append(TranscriptRow(line: index, range: range, y: y, isFirst: number == 0))
                    y += geometry.lineHeight
                }
            }
            let bottom = y + geometry.cardPadding.height
            return TranscriptBlockLayout(rows: rows, height: bottom, card: top...bottom)
        case .plain:
            var y: CGFloat = 0
            var isFirstShown = true
            for (index, line) in content.lines.enumerated() where line.visibility.isShown(expanded: expanded) {
                if isFirstShown, afterPrompt {
                    y += max(geometry.gap(line.gap), geometry.cardMarginBottom)
                } else if !(isFirst && isFirstShown) {
                    y += geometry.gap(line.gap)
                }
                isFirstShown = false
                let columns = geometry.columns(level: line.level)
                let ranges =
                    line.wraps
                    ? TranscriptWrap.rows(line.text, first: columns, rest: columns - line.hanging)
                    : [0..<line.text.utf16.count]
                for (number, range) in ranges.enumerated() {
                    rows.append(TranscriptRow(line: index, range: range, y: y, isFirst: number == 0))
                    y += geometry.lineHeight
                }
            }
            return TranscriptBlockLayout(rows: rows, height: y, card: nil)
        }
    }

    /// Index of the first row whose bottom is below `y`.
    func firstRow(below y: CGFloat, lineHeight: CGFloat) -> Int {
        var low = 0
        var high = rows.count
        while low < high {
            let mid = (low + high) / 2
            if rows[mid].y + lineHeight <= y {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}

/// Word wrapping by columns of a monospaced font.
nonisolated enum TranscriptWrap {
    /// UTF-16 ranges of the rows `text` wraps into.
    ///
    /// Breaks after a space when there is one in the row, inside a word otherwise. A row never
    /// stays empty, so a column count below one still makes progress.
    static func rows(_ text: String, first: Int, rest: Int) -> [Range<Int>] {
        let first = max(1, first)
        // Every column takes at least one UTF-8 byte, so a short string needs no scan.
        if text.utf8.count <= first {
            return [0..<text.utf16.count]
        }
        var ranges: [Range<Int>] = []
        var limit = first
        var rowStart = 0
        var column = 0
        var position = 0
        var breakAt: Int?
        var columnAtBreak = 0
        for scalar in text.unicodeScalars {
            let width = columns(of: scalar)
            if column + width > limit, column > 0 {
                if let soft = breakAt, soft > rowStart {
                    ranges.append(rowStart..<soft)
                    rowStart = soft
                    column -= columnAtBreak
                } else {
                    ranges.append(rowStart..<position)
                    rowStart = position
                    column = 0
                }
                breakAt = nil
                limit = max(1, rest)
            }
            position += scalar.utf16.count
            column += width
            if scalar == " " {
                breakAt = position
                columnAtBreak = column
            }
        }
        ranges.append(rowStart..<position)
        return ranges
    }

    /// Cells a scalar takes in a terminal: two for wide East Asian characters and emoji, none for marks.
    static func columns(of scalar: Unicode.Scalar) -> Int {
        let value = scalar.value
        if value < 0x300 { return 1 }
        switch value {
        case 0x300...0x36F, 0x200B...0x200F, 0xFE00...0xFE0F:
            return 0
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F,
            0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1FAFF, 0x20000...0x3FFFD:
            return 2
        default:
            return 1
        }
    }
}
