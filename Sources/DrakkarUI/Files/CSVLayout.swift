import AppKit
import DrakkarCore

/// A selected cell of a table, or a whole row.
struct CSVSelection: Equatable {
    /// The row of the table, which keeps it through a sort or a filter.
    var row: Int
    /// The column; `nil` for the whole row, picked by its number.
    var column: Int?
}

/// What a table view shows and where: the rows in their order, the columns' places, the selection.
///
/// The grid and its two rulers draw from it; the table view changes it.
@MainActor
final class CSVLayout {
    let table: CSVTable
    /// The rows shown, top to bottom: the filter's rows in the sort's order.
    var order: [Int]
    /// The left edge of each column in the grid, and the right edge of the last.
    private(set) var columnLeft: [CGFloat] = [0]
    /// The filter's text in lower case; `nil` without one.
    var query: String?
    var sort: CSVSort?
    var selection: CSVSelection?
    /// The column whose header is under the pointer.
    var hoveredColumn: Int?
    private let malformed: Set<Int>

    static let rowHeight = FilesMetrics.codeLineHeight

    init(table: CSVTable) {
        self.table = table
        order = Array(0..<table.rowCount)
        malformed = Set(table.malformedRows)
    }

    /// Places the columns at `widths`, one per column.
    func setWidths(_ widths: [CGFloat]) {
        var left: [CGFloat] = [0]
        left.reserveCapacity(widths.count + 1)
        for width in widths { left.append((left.last ?? 0) + width) }
        columnLeft = left
    }

    /// The width of all the columns together.
    var width: CGFloat { columnLeft.last ?? 0 }

    var columnCount: Int { columnLeft.count - 1 }

    func columnWidth(_ column: Int) -> CGFloat {
        columnLeft[column + 1] - columnLeft[column]
    }

    /// True for a row with another number of fields than the header.
    func isMalformed(_ row: Int) -> Bool {
        malformed.contains(row)
    }

    /// The column at `x` in the grid; `nil` past the last.
    func column(at x: CGFloat) -> Int? {
        guard x >= 0, x < width else { return nil }
        var low = 0
        var high = columnCount - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if columnLeft[mid] <= x { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// The columns that cross `minX..<maxX` in the grid.
    func columns(from minX: CGFloat, to maxX: CGFloat) -> Range<Int> {
        guard columnCount > 0, let first = column(at: max(0, minX)) else { return 0..<0 }
        let last = column(at: min(maxX, width - 0.5)) ?? (columnCount - 1)
        return first..<(last + 1)
    }

    /// The places in ``order`` of the rows that cross `minY..<maxY` in the grid.
    func positions(from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
        let first = max(0, Int(floor(minY / Self.rowHeight)))
        let last = min(order.count, Int(ceil(maxY / Self.rowHeight)))
        return first < last ? first..<last : 0..<0
    }

    /// The place of `row` in ``order``; `nil` when the filter leaves it out.
    func position(of row: Int) -> Int? {
        if query == nil, sort == nil { return row < order.count ? row : nil }
        return order.firstIndex(of: row)
    }

    /// The text a cell shows on its one line: line breaks and tabs inside it read as spaces.
    func shownText(_ row: Int, _ column: Int) -> String {
        let text = table.cell(row, column)
        guard text.contains(where: { $0 == "\n" || $0 == "\t" || $0 == "\r" || $0 == "\r\n" }) else { return text }
        return String(text.map { $0 == "\n" || $0 == "\t" || $0 == "\r" || $0 == "\r\n" ? " " : $0 })
    }
}

/// Fonts and widths of the table's text.
@MainActor
enum CSVText {
    static var cellFont: NSFont { FilesFonts.code }
    static var headerFont: NSFont { FilesFonts.csvHeader }

    /// The width of one character of the code font: the table measures columns in characters.
    static var advance: CGFloat {
        ("0" as NSString).size(withAttributes: [.font: cellFont]).width
    }

    /// The width of a column as wide as its content: its widest characters, between the minimum and the maximum.
    static func fittedWidth(characters: Int) -> CGFloat {
        let wanted = (CGFloat(characters) * advance + FilesMetrics.csvColumnSlack).rounded()
        return min(FilesMetrics.csvColumnMaxWidth, max(FilesMetrics.csvColumnMinWidth, wanted))
    }

    /// Draws `text` on one line in `rect`, cut with `…` when it is longer, aligned to the right for a number.
    static func draw(_ text: String, in rect: NSRect, font: NSFont, color: RGBA, alignsRight: Bool) {
        guard !text.isEmpty, rect.width > 0 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignsRight ? .right : .left
        let height = ceil(font.ascender - font.descender)
        let line = NSRect(
            x: rect.minX,
            y: rect.minY + ((rect.height - height) / 2).rounded(),
            width: rect.width,
            height: height
        )
        (text as NSString).draw(
            with: line,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: font, .foregroundColor: color.nsColor, .paragraphStyle: style]
        )
    }

    /// The width `text` takes on one line.
    static func width(of text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}
