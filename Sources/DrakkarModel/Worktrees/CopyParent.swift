#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension Inventory {
    /// The workspace an agent's copy or an external worktree is shown under, the one an agent's copy was made from:
    /// the workspace its marker's root names, else the nearest workspace among the worktrees it is inside; `nil` for
    /// the main checkout.
    ///
    /// The one rule wherever it is worked out: the window over its lists, a host's engine over its disk.
    ///
    /// - Parameters:
    ///   - entry: The copy.
    ///   - root: The project's main checkout, as the project was opened.
    ///   - workspaces: Normalized paths of the workspaces listed.
    /// - Returns: The workspace's folder, `nil` for the main checkout.
    package func copyParent(of entry: ClassifiedWorktree, root: URL, workspaces: Set<String>) -> URL? {
        let mainKeys = Set([root, entries.first?.worktree.path].compactMap(\.self).map(PathKey.normalized))
        let workspace = { (key: String) in
            self.entries.first { $0.kind.isWorkspace && PathKey.normalized($0.worktree.path) == key }?.worktree.path
        }
        if let marked = entry.marker?.root.map({ PathKey.normalized(URL(filePath: $0, directoryHint: .isDirectory)) }) {
            if mainKeys.contains(marked) { return nil }
            if workspaces.contains(marked), let found = workspace(marked) { return found }
        }
        var parent = entry.parent
        // Bounded: the parents come from paths and markers, a loop must not hang the read.
        for _ in 0..<entries.count {
            guard let current = parent else { break }
            let key = PathKey.normalized(current)
            if mainKeys.contains(key) { return nil }
            if workspaces.contains(key), let found = workspace(key) { return found }
            parent = entries.first { PathKey.normalized($0.worktree.path) == key }?.parent
        }
        return nil
    }
}
