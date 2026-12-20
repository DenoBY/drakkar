/// The Git log's side columns: the widths the user dragged them to, and whether the branches column is hidden.
package struct GitLogColumns: Sendable, Equatable {
    /// Width the user dragged the branches column to, `nil` for the default; the layout keeps it in limits.
    ///
    /// Comes from the app state, and from the edge itself while it is dragged; kept while the column is hidden.
    package var wantedTree: Double?
    /// Width the user dragged the details column to, `nil` for the default.
    package var wantedDetails: Double?
    /// True while the branches column is hidden or closing.
    package private(set) var isTreeHidden: Bool
    /// True once the branches column finished closing: it and its edge are off screen.
    package private(set) var isTreeClosed: Bool

    /// Columns whose branches start hidden, closed already, when `treeHidden`.
    package init(wantedTree: Double? = nil, wantedDetails: Double? = nil, treeHidden: Bool = false) {
        self.wantedTree = wantedTree
        self.wantedDetails = wantedDetails
        isTreeHidden = treeHidden
        isTreeClosed = treeHidden
    }

    /// Hides or shows the branches column: shown, it opens at once; hidden, it closes at once unless it `slides`,
    /// when ``slideEnded(hiding:)`` closes it.
    ///
    /// - Returns: False when the column already was so, and nothing changed.
    package mutating func hideTree(_ hidden: Bool, slides: Bool) -> Bool {
        guard hidden != isTreeHidden else { return false }
        isTreeHidden = hidden
        if !hidden || !slides { isTreeClosed = hidden }
        return true
    }

    /// The slide that hid (`hidden`) or showed the column ended: a hiding one closes it, unless it was shown again
    /// meanwhile.
    ///
    /// - Returns: True when the column closed.
    package mutating func slideEnded(hiding hidden: Bool) -> Bool {
        guard hidden, isTreeHidden, !isTreeClosed else { return false }
        isTreeClosed = true
        return true
    }
}
