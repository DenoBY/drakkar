import DrakkarModel
import Foundation

/// Vertical positions of diff rows and the views shown below lines.
///
/// Rows have fixed heights by kind; an accessory (a note, a note editor) adds its height
/// below its line. Lookups are binary searches so long files stay cheap to draw.
package struct DiffLayout: Sendable {
    /// Top of each row, plus the end of the last one.
    private var tops: [CGFloat]
    package let topPadding: CGFloat
    package let bottomPadding: CGFloat

    /// Lays out rows from the top padding down.
    ///
    /// - Parameters:
    ///   - rows: Rows in display order.
    ///   - rowHeight: Height of line and hunk header rows.
    ///   - foldHeight: Height of fold rows.
    ///   - topPadding: Space above the first row.
    ///   - bottomPadding: Space below the last row.
    ///   - accessoryHeight: Extra height below a line, for its accessory view.
    package init(
        rows: [DiffRow],
        rowHeight: CGFloat,
        foldHeight: CGFloat,
        topPadding: CGFloat,
        bottomPadding: CGFloat,
        accessoryHeight: (DiffLineID) -> CGFloat = { _ in 0 }
    ) {
        self.topPadding = topPadding
        self.bottomPadding = bottomPadding
        var tops: [CGFloat] = []
        tops.reserveCapacity(rows.count + 1)
        var y = topPadding
        for row in rows {
            tops.append(y)
            switch row {
            case .line(let line): y += rowHeight + accessoryHeight(line.id)
            case .hunkHeader: y += rowHeight
            case .fold: y += foldHeight
            }
        }
        tops.append(y)
        self.tops = tops
    }

    /// Number of rows laid out.
    package var rowCount: Int { tops.count - 1 }

    /// Height of the whole document, paddings included.
    package var totalHeight: CGFloat { tops[tops.count - 1] + bottomPadding }

    /// Top of row `index`.
    package func top(of index: Int) -> CGFloat { tops[index] }

    /// Height of row `index` with its accessory.
    package func height(of index: Int) -> CGFloat { tops[index + 1] - tops[index] }

    /// The row at `y`, `nil` above the first row or below the last.
    package func row(at y: CGFloat) -> Int? {
        guard rowCount > 0, y >= tops[0], y < tops[rowCount] else { return nil }
        return lastRow(startingAtOrAbove: y)
    }

    /// Rows that intersect `minY..<maxY`.
    package func rows(from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
        guard rowCount > 0, maxY > tops[0], minY < tops[rowCount] else { return 0..<0 }
        let first = lastRow(startingAtOrAbove: max(minY, tops[0]))
        var last = lastRow(startingAtOrAbove: min(maxY, tops[rowCount]))
        if tops[last] < maxY {
            last += 1
        }
        return first..<min(last, rowCount)
    }

    private func lastRow(startingAtOrAbove y: CGFloat) -> Int {
        var low = 0
        var high = rowCount
        while low < high {
            let middle = (low + high) / 2
            if tops[middle] <= y {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return max(0, low - 1)
    }
}
