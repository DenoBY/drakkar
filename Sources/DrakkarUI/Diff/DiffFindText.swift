import DrakkarModel
import Foundation

/// A search hit in a diff line.
package nonisolated struct DiffTextMatch: Sendable, Hashable {
    package var line: DiffLineID
    /// UTF-16 offsets in the line.
    package var range: Range<Int>

    package init(line: DiffLineID, range: Range<Int>) {
        self.line = line
        self.range = range
    }
}

/// What find searches in a diff: the rows on screen as one text, a line each, and the way back from a hit to its row.
///
/// The text is searched as the editor searches a file (``TextQuery``), so the options and the time limit are the
/// editor's. A hit that runs over a line break keeps the part in the row it starts in.
package nonisolated struct DiffFindText: Sendable, Hashable {
    /// The rows' text, a line break between each two.
    package let text: String
    private let lines: [DiffLineID]
    /// Where each row starts in ``text`` and where it ends, in UTF-16 offsets.
    private let spans: [Range<Int>]

    /// Joins `rows`, top to bottom.
    package init(_ rows: [DiffRowLine]) {
        var spans: [Range<Int>] = []
        spans.reserveCapacity(rows.count)
        var start = 0
        for row in rows {
            let length = (row.text as NSString).length
            spans.append(start..<(start + length))
            start += length + 1
        }
        self.spans = spans
        lines = rows.map(\.id)
        text = rows.map(\.text).joined(separator: "\n")
    }

    /// Puts hits found in ``text`` back on their rows.
    ///
    /// - Parameter ranges: UTF-16 ranges in ``text``, in the order the search found them.
    /// - Returns: The hits by row, top to bottom; a hit that starts on a line break is dropped.
    package func matches(_ ranges: [NSRange]) -> [DiffTextMatch] {
        var result: [DiffTextMatch] = []
        result.reserveCapacity(ranges.count)
        var row = 0
        for range in ranges where range.length > 0 {
            while row < spans.count, spans[row].upperBound < range.location { row += 1 }
            guard row < spans.count else { break }
            let span = spans[row]
            let lower = range.location
            let upper = min(NSMaxRange(range), span.upperBound)
            guard lower >= span.lowerBound, upper > lower else { continue }
            result.append(
                DiffTextMatch(line: lines[row], range: (lower - span.lowerBound)..<(upper - span.lowerBound))
            )
        }
        return result
    }
}
