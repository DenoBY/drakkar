/// A shown row of a tree, as the keyboard sees it.
package nonisolated struct TreeNode: Sendable, Hashable {
    package var depth: Int
    package var isFolder: Bool
    /// True for a folder whose children are shown below it.
    package var isExpanded: Bool
    /// False for a row the cursor passes over, as a click does not select it either.
    package var isSelectable: Bool

    package init(depth: Int, isFolder: Bool, isExpanded: Bool, isSelectable: Bool = true) {
        self.depth = depth
        self.isFolder = isFolder
        self.isExpanded = isExpanded
        self.isSelectable = isSelectable
    }
}

/// A key that moves through a tree.
package nonisolated enum TreeKey: Sendable, Hashable {
    case up
    case down
    case first
    case last
    /// →: opens a closed folder, steps into an open one.
    case right
    /// ←: closes an open folder, otherwise steps out to the parent.
    case left
    /// ↵: opens or closes a folder.
    case enter
}

/// What a key does to a tree, by row index.
package nonisolated enum TreeStep: Sendable, Hashable {
    case move(to: Int)
    case expand(Int)
    case collapse(Int)
}

/// Keyboard moves through the shown rows of a tree.
package nonisolated enum TreeNavigation {
    /// Returns what `key` does with the cursor on row `cursor` (`nil` for none), or `nil` when it does nothing.
    ///
    /// Without a cursor ↑ and End pick the last row, ↵ nothing and every other key the first. Rows that are not
    /// selectable are passed over.
    package static func step(_ key: TreeKey, from cursor: Int?, in nodes: [TreeNode]) -> TreeStep? {
        let selectable = nodes.indices.filter { nodes[$0].isSelectable }
        guard let firstRow = selectable.first, let lastRow = selectable.last else { return nil }
        guard let cursor, nodes.indices.contains(cursor) else {
            return start(key, firstRow: firstRow, lastRow: lastRow)
        }
        let target: Int?
        switch key {
        case .up:
            target = selectable.last { $0 < cursor }
        case .down:
            target = selectable.first { $0 > cursor }
        case .first:
            target = firstRow
        case .last:
            target = lastRow
        case .right:
            return right(from: cursor, in: nodes)
        case .left:
            return left(from: cursor, in: nodes)
        case .enter:
            return enter(from: cursor, in: nodes)
        }
        guard let target, target != cursor else { return nil }
        return .move(to: target)
    }

    private static func start(_ key: TreeKey, firstRow: Int, lastRow: Int) -> TreeStep? {
        switch key {
        case .enter: nil
        case .up, .last: .move(to: lastRow)
        case .down, .first, .left, .right: .move(to: firstRow)
        }
    }

    private static func left(from cursor: Int, in nodes: [TreeNode]) -> TreeStep? {
        let node = nodes[cursor]
        if node.isFolder, node.isExpanded { return .collapse(cursor) }
        guard let parent = nodes[..<cursor].lastIndex(where: { $0.depth < node.depth }), nodes[parent].isSelectable
        else { return nil }
        return .move(to: parent)
    }

    private static func enter(from cursor: Int, in nodes: [TreeNode]) -> TreeStep? {
        let node = nodes[cursor]
        guard node.isFolder else { return nil }
        return node.isExpanded ? .collapse(cursor) : .expand(cursor)
    }

    private static func right(from cursor: Int, in nodes: [TreeNode]) -> TreeStep? {
        let node = nodes[cursor]
        guard node.isFolder else { return nil }
        guard node.isExpanded else { return .expand(cursor) }
        let child = cursor + 1
        guard nodes.indices.contains(child), nodes[child].depth > node.depth, nodes[child].isSelectable else {
            return nil
        }
        return .move(to: child)
    }
}

/// What Expand all and Collapse all of a tree's header can do, from the rows it shows.
///
/// A folder hidden inside a closed one does not count: the shown rows decide whether the button is dim.
package nonisolated struct TreeFolds: Sendable, Hashable {
    /// A shown folder is closed: Expand all has something to open.
    package var canExpand: Bool
    /// A shown folder is open: Collapse all has something to close.
    package var canCollapse: Bool

    package init(canExpand: Bool, canCollapse: Bool) {
        self.canExpand = canExpand
        self.canCollapse = canCollapse
    }

    /// The folds of the rows `nodes`, top to bottom.
    package init(_ nodes: [TreeNode]) {
        canExpand = nodes.contains { $0.isFolder && !$0.isExpanded }
        canCollapse = nodes.contains { $0.isFolder && $0.isExpanded }
    }
}
