#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension GitParser {
    /// Parses `git diff --numstat -z`.
    ///
    /// - Parameter output: The text git printed.
    /// - Returns: Line counts per file in git's order; binary files have `nil` counts.
    package static func numstat(_ output: String) -> [DiffStat] {
        numstat(fields: nulFields(output)[...])
    }

    /// Parses `git diff --raw --numstat -z`: the files a diff changes, without its patch.
    ///
    /// - Parameter output: The text git printed: one raw record per file, then the line counts.
    /// - Returns: One change per file in git's order; binary files have `nil` counts.
    package static func changedFiles(_ output: String) -> [FileChange] {
        var tokens = nulFields(output)[...]
        var changes: [FileChange] = []
        records: while let record = tokens.first, record.hasPrefix(":") {
            tokens.removeFirst()
            // `:100644 100644 <old> <new> R086`, then the path; a rename or a copy sends both paths.
            guard let status = record.split(separator: " ").last?.first, let path = tokens.popFirst() else { break }
            switch status {
            case "R", "C":
                guard let new = tokens.popFirst() else { break records }
                changes.append(FileChange(path: new, oldPath: path, kind: status == "R" ? .renamed : .copied))
            case "A": changes.append(FileChange(path: path, kind: .added))
            case "D": changes.append(FileChange(path: path, kind: .deleted))
            case "U": changes.append(FileChange(path: path, kind: .conflicted))
            default: changes.append(FileChange(path: path, kind: .modified))
            }
        }
        let counts = Dictionary(numstat(fields: tokens).map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return changes.map { change in
            var counted = change
            counted.additions = counts[change.path]?.additions
            counted.deletions = counts[change.path]?.deletions
            return counted
        }
    }

    /// Parses `git log --format='%x01%H %P' --raw --numstat -z` over several commits: the files each one changes.
    ///
    /// - Parameter output: The text git printed: for each commit `\u{1}`, its hash, its parents and a NUL, then its
    ///   raw records and line counts as ``changedFiles(_:)`` reads them.
    /// - Returns: The changes of each commit by its hash, with its first parent; a commit that changes nothing has
    ///   none.
    package static func changedFilesByCommit(_ output: String) -> [String: CommitChanges] {
        var byCommit: [String: CommitChanges] = [:]
        for chunk in output.split(separator: "\u{1}") {
            guard let end = chunk.firstIndex(of: "\0") else { continue }
            let header = chunk[..<end].split(separator: " ")
            guard let hash = header.first else { continue }
            // A newline parts the header from the records, when there are any.
            let records = chunk[chunk.index(after: end)...].drop { $0 == "\n" }
            byCommit[String(hash)] = CommitChanges(
                hash: String(hash),
                parent: header.dropFirst().first.map(String.init),
                changes: changedFiles(String(records))
            )
        }
        return byCommit
    }

    private static func numstat(fields: ArraySlice<String>) -> [DiffStat] {
        var stats: [DiffStat] = []
        var tokens = fields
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
