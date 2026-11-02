import AppKit
import DrakkarCore

/// The geometry of the completion list: which items are in view and how tall the popup is.
///
/// Rows start at the top under a small inset and the footer sits at the bottom; the height
/// covers exactly the rows in view, so the popup shrinks and grows with every filter change.
struct CompletionListLayout: Equatable {
    /// How many items the list holds.
    let count: Int
    /// The index of the topmost item in view.
    let first: Int

    /// Keeps `selected` in view, scrolling from `previousFirst` as little as possible.
    init(count: Int, selected: Int, previousFirst: Int) {
        let visible = FilesMetrics.completionVisibleRows
        var first = previousFirst
        if selected < first { first = selected }
        if selected >= first + visible { first = selected - visible + 1 }
        self.count = max(0, count)
        self.first = max(0, min(first, self.count - visible))
    }

    /// Rows in view.
    var rows: Int { min(count, FilesMetrics.completionVisibleRows) }

    /// The items in view, top to bottom.
    var visibleItems: Range<Int> { first..<(first + rows) }

    /// The bottom of the last row.
    var listBottom: CGFloat { Self.inset + CGFloat(rows) * FilesMetrics.completionRow }

    /// The popup's height: the rows in view, the divider and the footer.
    var height: CGFloat { listBottom + Self.inset + FilesMetrics.completionFooter }

    /// The item at a point of the popup, `nil` off the rows.
    func item(atY y: CGFloat) -> Int? {
        guard y >= Self.inset, y < listBottom else { return nil }
        return first + Int((y - Self.inset) / FilesMetrics.completionRow)
    }

    static let inset = CGFloat(DesignTokens.Space.s4)
}

/// Tells a real move of the pointer from the events AppKit sends when views move under a still one.
struct CompletionPointerMotion: Equatable {
    private var last: NSPoint

    init(at point: NSPoint) {
        last = point
    }

    /// Notes where the pointer is; true when that is a new place.
    mutating func moved(to point: NSPoint) -> Bool {
        defer { last = point }
        return point != last
    }
}
