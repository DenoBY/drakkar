#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension StatusSnapshot {
    /// Returns the snapshot without the untracked and ignored paths of worktrees nested in this one.
    ///
    /// An agent's copy inside a workspace shows up in the workspace's status as an untracked folder;
    /// it is not the workspace's work.
    ///
    /// - Parameter nested: Paths of nested worktrees relative to this one.
    /// - Returns: The snapshot with tracked changes, and every other path, left as they were.
    package func excluding(nested: [String]) -> StatusSnapshot {
        let folders = nested.map(Self.trimmedSlashes).filter { !$0.isEmpty }
        guard !folders.isEmpty else {
            return self
        }
        func isNested(_ path: String) -> Bool {
            let path = Self.trimmedSlashes(path)
            return folders.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        var snapshot = self
        snapshot.changes.removeAll { $0.kind == .untracked && isNested($0.path) }
        snapshot.ignored.removeAll(where: isNested)
        return snapshot
    }

    private static func trimmedSlashes(_ path: String) -> String {
        var path = Substring(path)
        while path.hasPrefix("/") {
            path = path.dropFirst()
        }
        while path.hasSuffix("/") {
            path = path.dropLast()
        }
        return String(path)
    }
}
