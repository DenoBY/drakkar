import Foundation

extension GitParser {
    /// Parses `git diff --numstat -z`.
    ///
    /// - Parameter output: The text git printed.
    /// - Returns: Line counts per file in git's order; binary files have `nil` counts.
    package static func numstat(_ output: String) -> [DiffStat] {
        var stats: [DiffStat] = []
        var tokens = nulFields(output)[...]
        while let token = tokens.popFirst() {
            let parts = token.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            var path = String(parts[2])
            var oldPath: String?
            // A rename leaves the path empty and sends the old and new paths as the next two fields.
            if path.isEmpty {
                guard let old = tokens.popFirst(), let new = tokens.popFirst() else { break }
                oldPath = old
                path = new
            }
            stats.append(DiffStat(path: path, oldPath: oldPath, additions: Int(parts[0]), deletions: Int(parts[1])))
        }
        return stats
    }
}
