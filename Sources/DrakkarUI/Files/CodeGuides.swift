import Foundation

/// Where the editor draws its indent guides and the right margin.
///
/// A guide runs down every indentation level from the first: a block's lines carry one in the
/// column its opening line starts at, and none at column 0. Blank lines take the shallower of
/// the lines around them, so a guide runs through them inside a block and stops before a line
/// indented less.
enum CodeGuides {
    /// The right margin stands just after this column.
    static let rightMarginColumn = 120

    /// Columns the leading spaces and tabs of a line take, a tab running to the next stop.
    /// - Parameters:
    ///   - line: The line's UTF-16 code units; a line break ends it.
    ///   - tabColumns: Columns between tab stops.
    /// - Returns: `nil` when the line has nothing but whitespace.
    static func indent(of line: some Sequence<UInt16>, tabColumns: Int) -> Int? {
        var columns = 0
        for unit in line {
            switch unit {
            case 0x20: columns += 1
            case 0x09: columns += tabColumns - columns % tabColumns
            case 0x0A, 0x0D: return nil
            default: return columns
            }
        }
        return nil
    }

    /// The columns guides run through on each line.
    /// - Parameters:
    ///   - indents: Indentation of each line in columns, `nil` for a blank line. A blank line at
    ///     either end has no line beyond it, so the caller passes the nearest non-blank line around
    ///     the lines it draws.
    ///   - unit: Columns of one indentation level.
    /// - Returns: For each line its guides' columns, left to right: the levels its indentation
    ///   passes in whole levels, so the ` * ` of a doc comment, one column past its `/**`, adds none.
    static func columns(indents: [Int?], unit: Int) -> [[Int]] {
        let unit = max(1, unit)
        var above: [Int?] = []
        above.reserveCapacity(indents.count)
        var last: Int?
        for indent in indents {
            last = indent ?? last
            above.append(last)
        }
        var result = [[Int]](repeating: [], count: indents.count)
        var below: Int?
        for index in indents.indices.reversed() {
            below = indents[index] ?? below
            let width = indents[index] ?? min(above[index] ?? 0, below ?? 0)
            let levels = width / unit
            if levels > 1 { result[index] = (1..<levels).map { $0 * unit } }
        }
        return result
    }
}
