#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension GitParser {
    /// Parses `git worktree list --porcelain -z`.
    ///
    /// Git prints absolute paths; a relative one (worktrees made with
    /// `worktree.useRelativePaths`, Git 2.48+) resolves against `base` in case a git version prints it as stored.
    ///
    /// - Parameters:
    ///   - output: The text git printed.
    ///   - base: The directory git ran in; without it a relative path stays relative.
    /// - Returns: Worktrees in git's order, the main checkout first.
    package static func worktrees(_ output: String, relativeTo base: URL? = nil) -> [Worktree] {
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
                current = Worktree(path: worktreePath(value, relativeTo: base), head: nil, branch: nil)
                continue
            }
            current?.apply(key: key, value: value)
        }
        return result
    }

    private static func worktreePath(_ value: String, relativeTo base: URL?) -> URL {
        guard !value.hasPrefix("/"), let base else {
            return URL(filePath: value, directoryHint: .isDirectory)
        }
        return base.appending(path: value, directoryHint: .isDirectory).standardizedFileURL
    }
}

extension Worktree {
    fileprivate mutating func apply(key: Substring, value: String) {
        switch key {
        case "HEAD": head = value
        case "branch": branch = String(value.trimmingPrefix("refs/heads/"))
        case "bare": isBare = true
        case "detached": isDetached = true
        case "locked": lockReason = value
        case "prunable": prunableReason = value
        default: break
        }
    }
}
