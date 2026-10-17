import Foundation

/// A markdown table kept as cells, so the layout can fit its columns to the width of the view.
///
/// The cells live in the text of the line that holds the table, separated by newlines: search finds
/// text in them like in any other line, and a query never matches across two cells.
nonisolated struct TranscriptTable: Hashable {
    /// UTF-16 ranges of the cells in the line's text, by row and then by column; row 0 is the header.
    var cells: [[Range<Int>]]
    /// Columns the widest cell of each column takes on one row.
    var natural: [Int]
    /// Columns the longest word of each column takes.
    var longestWord: [Int]

    /// Separates cells in the line's text; never drawn.
    static let separator = "\n"
    /// A column is never squeezed below its longest word, up to this many columns; longer words break.
    static let wordLimit = 24

    var columnCount: Int { natural.count }

    /// Columns the borders and cell padding take: `│ ` before each cell, ` ` after it, `│` at the end.
    var chrome: Int { 3 * columnCount + 1 }

    /// The table of rows of cell runs; rows shorter than the widest one get empty cells.
    ///
    /// - Returns: The runs of the whole table, with separators, and the table that indexes them.
    static func make(rows: [[[TranscriptRun]]], separatorInk: TranscriptInk) -> ([TranscriptRun], TranscriptTable) {
        let columns = rows.map(\.count).max() ?? 0
        var runs: [TranscriptRun] = []
        var cells: [[Range<Int>]] = []
        var natural = Array(repeating: 0, count: columns)
        var longestWord = Array(repeating: 0, count: columns)
        var offset = 0
        for (index, row) in rows.enumerated() {
            var ranges: [Range<Int>] = []
            for column in 0..<columns {
                if index > 0 || column > 0 {
                    runs.append(TranscriptRun(text: separator, ink: separatorInk))
                    offset += separator.utf16.count
                }
                // Expanded here as the line will expand them, or the ranges would miss the cells.
                let cell = column < row.count ? row[column].map { $0.expandingTabs() } : []
                let text = cell.map(\.text).joined()
                let length = text.utf16.count
                runs += cell
                ranges.append(offset..<(offset + length))
                offset += length
                natural[column] = max(natural[column], TranscriptWrap.width(text))
                for word in text.split(separator: " ") {
                    longestWord[column] = max(longestWord[column], TranscriptWrap.width(word))
                }
            }
            cells.append(ranges)
        }
        return (runs, TranscriptTable(cells: cells, natural: natural, longestWord: longestWord))
    }

    /// Widths of the columns in `available` columns of text, borders excluded, as a browser lays out
    /// a table with `table-layout: auto`.
    ///
    /// Columns that fit their share keep their natural width; the long ones split the rest evenly, and
    /// their text wraps. No column gets narrower than `minimum`: when even that does not fit, the
    /// table is wider than `available` and scrolls sideways.
    ///
    /// - Parameters:
    ///   - natural: Columns the widest cell of each column takes on one row.
    ///   - minimum: The narrowest each column may get.
    ///   - available: Columns of text the view has room for.
    /// - Returns: The width of each column, in columns of text.
    static func columnWidths(natural: [Int], minimum: [Int], available: Int) -> [Int] {
        if natural.reduce(0, +) <= available {
            return natural
        }
        let floor = zip(natural, minimum).map { min($0, $1) }
        if floor.reduce(0, +) >= available {
            return floor
        }
        var widths = natural
        var open = Array(natural.indices)
        var remaining = available
        // A column that fits the even share of what is left keeps its natural width, which leaves
        // more for the others; repeat until every column left is wider than its share.
        while fix(&open, &widths, &remaining, where: { natural[$0] <= $1 }, width: { natural[$0] }) {}
        // Then no column goes below its minimum, which leaves less for the rest.
        while fix(&open, &widths, &remaining, where: { floor[$0] > $1 }, width: { floor[$0] }) {}
        guard !open.isEmpty else { return widths }
        let share = remaining / open.count
        let extra = remaining % open.count
        for (rank, column) in open.enumerated() {
            widths[column] = share + (rank < extra ? 1 : 0)
        }
        return widths
    }

    /// Gives each open column that `matches` the even share of `remaining` its `width` and closes it.
    ///
    /// - Returns: True when some column was closed.
    private static func fix(
        _ open: inout [Int],
        _ widths: inout [Int],
        _ remaining: inout Int,
        where matches: (Int, Int) -> Bool,
        width: (Int) -> Int
    ) -> Bool {
        guard !open.isEmpty else { return false }
        let share = remaining / open.count
        let closing = open.filter { matches($0, share) }
        guard !closing.isEmpty else { return false }
        for column in closing {
            widths[column] = width(column)
            remaining -= widths[column]
        }
        open.removeAll { closing.contains($0) }
        return true
    }

    /// A box-drawing rule across columns of `widths`: `┌─┬─┐`, `├─┼─┤` or `└─┴─┘`.
    static func rule(_ kind: TranscriptTableRule, widths: [Int]) -> String {
        let (left, middle, right) =
            switch kind {
            case .top: ("┌", "┬", "┐")
            case .middle: ("├", "┼", "┤")
            case .bottom: ("└", "┴", "┘")
            }
        return left + widths.map { String(repeating: "─", count: $0 + 2) }.joined(separator: middle) + right
    }

    /// The borders of a row of cells: `│` at each column edge, spaces between.
    static func borders(widths: [Int]) -> String {
        "│" + widths.map { String(repeating: " ", count: $0 + 2) + "│" }.joined()
    }

    /// Column of the text of each cell from the left edge of the table, for columns of `widths`.
    static func cellColumns(widths: [Int]) -> [Int] {
        var columns: [Int] = []
        var column = 2
        for width in widths {
            columns.append(column)
            column += width + 3
        }
        return columns
    }
}

/// Which box-drawing rule a table row is.
nonisolated enum TranscriptTableRule: Hashable {
    case top
    case middle
    case bottom
}
