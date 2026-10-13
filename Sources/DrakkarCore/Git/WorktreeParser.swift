import Foundation

extension GitParser {
    /// Parses `git worktree list --porcelain -z`.
    ///
    /// - Parameter output: The text git printed.
    /// - Returns: Worktrees in git's order, the main checkout first.
    package static func worktrees(_ output: String) -> [Worktree] {
        var result: [Worktree] = []
        var current: Worktree?
        // An empty field ends a record; the last record may end without one.
        for field in fields(output, separator: 0) + [""] {
            if field.isEmpty {
                if let worktree = current {
                    result.append(worktree)
                }
                current = nil
                continue
            }
            let parts = field.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            let key = parts[0]
            let value = parts.count == 2 ? String(parts[1]) : ""
            if key == "worktree" {
                current = Worktree(path: URL(filePath: value, directoryHint: .isDirectory), head: nil, branch: nil)
                continue
            }
            switch key {
            case "HEAD": current?.head = value
            case "branch": current?.branch = String(value.trimmingPrefix("refs/heads/"))
            case "bare": current?.isBare = true
            case "locked": current?.isLocked = true
            case "prunable": current?.isPrunable = true
            default: break
            }
        }
        return result
    }
}
