import Foundation

/// Where the editor draws its indent guides and the right margin.
///
/// A block's lines carry a guide in the column its opening line starts at, the nearest line above
/// indented less; none at column 0. Blank lines take the shallower of the lines around them, so a
/// guide runs through them inside a block and stops before a line indented less.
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
    ///
    /// A guide stands where an opening line starts, not at each multiple of an indentation unit: in
    /// a 4-space file lines indented by 2 inside a string add no guides between the levels.
    /// - Parameters:
    ///   - indents: Indentation of each line in columns, `nil` for a blank line. A blank line at
    ///     either end has no line beyond it, so the caller passes the nearest non-blank line around
    ///     the lines it draws.
    ///   - openers: Indentation of the lines above the first that open the blocks it is in, from
    ///     the outermost: each the nearest line above the next one indented less.
    /// - Returns: For each line its guides' columns, left to right: the openers it is at least two
    ///   columns deeper than, so the ` * ` of a doc comment, one column past its `/**`, adds none.
    static func columns(indents: [Int?], openers: [Int] = []) -> [[Int]] {
        var above: [Int?] = []
        above.reserveCapacity(indents.count)
        var last: Int?
        for indent in indents {
            last = indent ?? last
            above.append(last)
        }
        var widths = [Int](repeating: 0, count: indents.count)
        var below: Int?
        for index in indents.indices.reversed() {
            below = indents[index] ?? below
            widths[index] = indents[index] ?? min(above[index] ?? 0, below ?? 0)
        }
        var open = openers
        return widths.map { width in
            while let top = open.last, top >= width { open.removeLast() }
            let guides = open.filter { $0 > 0 && width - $0 >= 2 }
            open.append(width)
            return guides
        }
    }

    /// The openers of a line, from the indents of the lines above it, nearest first: each line
    /// indented less than all nearer ones, down to column 0.
    /// - Parameter indentsAbove: Indentation of the lines above, nearest first, `nil` for a blank line.
    /// - Returns: Their columns from the outermost, as ``columns(indents:openers:)`` takes them.
    static func openers(indentsAbove: some Sequence<Int?>) -> [Int] {
        var openers: [Int] = []
        for case let indent? in indentsAbove where indent < (openers.last ?? .max) {
            openers.append(indent)
            if indent == 0 { break }
        }
        return openers.reversed()
    }
}
