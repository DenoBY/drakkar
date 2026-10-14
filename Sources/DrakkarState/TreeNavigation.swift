/// A shown row of a tree, as the keyboard sees it.
package nonisolated struct TreeNode: Sendable, Hashable {
    package var depth: Int
    package var isFolder: Bool
    /// True for a folder whose children are shown below it.
    package var isExpanded: Bool

    package init(depth: Int, isFolder: Bool, isExpanded: Bool) {
        self.depth = depth
        self.isFolder = isFolder
        self.isExpanded = isExpanded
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
    /// Without a cursor ↑ and End pick the last row and every other key the first.
    package static func step(_ key: TreeKey, from cursor: Int?, in nodes: [TreeNode]) -> TreeStep? {
        guard !nodes.isEmpty else { return nil }
        guard let cursor, nodes.indices.contains(cursor) else {
            return .move(to: key == .up || key == .last ? nodes.count - 1 : 0)
        }
        let node = nodes[cursor]
        let target: Int?
        switch key {
        case .up:
            target = cursor - 1
        case .down:
            target = cursor + 1
        case .first:
            target = 0
        case .last:
            target = nodes.count - 1
        case .right:
            return right(from: cursor, in: nodes)
        case .left:
            if node.isFolder, node.isExpanded { return .collapse(cursor) }
            target = nodes[..<cursor].lastIndex { $0.depth < node.depth }
        }
        guard let target, target != cursor, nodes.indices.contains(target) else { return nil }
        return .move(to: target)
    }

    private static func right(from cursor: Int, in nodes: [TreeNode]) -> TreeStep? {
        let node = nodes[cursor]
        guard node.isFolder else { return nil }
        guard node.isExpanded else { return .expand(cursor) }
        let child = cursor + 1
        return nodes.indices.contains(child) && nodes[child].depth > node.depth ? .move(to: child) : nil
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
