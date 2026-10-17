import Foundation

extension GitParser {
    /// Parses `git status --porcelain=v2 -z --branch [--untracked-files=all] [--ignored]`.
    ///
    /// A file with both index and work tree changes (`MM`) yields two changes: a staged one
    /// with the index kind and an unstaged one with the work tree kind.
    ///
    /// - Parameter output: The text git printed.
    /// - Returns: The branch state and changes in git's order; unknown records are skipped.
    package static func status(_ output: String) -> StatusSnapshot {
        var snapshot = StatusSnapshot(branch: nil, head: nil)
        var hasCounts = false
        var tokens = nulFields(output)[...]
        while let token = tokens.popFirst() {
            switch token.first {
            case "#":
                applyHeader(token, to: &snapshot)
                hasCounts = hasCounts || token.hasPrefix("# branch.ab ")
            case "1", "2", "u":
                snapshot.changes += trackedChanges(token, rest: &tokens)
            case "?":
                snapshot.changes += recordPath(token).map { [FileChange(path: $0, kind: .untracked)] } ?? []
            case "!":
                snapshot.ignored += recordPath(token).map { [$0] } ?? []
            default:
                continue
            }
        }
        // git prints `branch.ab` whenever the upstream is set and its commit is present.
        snapshot.isUpstreamGone = snapshot.upstream != nil && !hasCounts
        return snapshot
    }

    /// Changes of an ordinary (`1`), renamed or copied (`2`) or unmerged (`u`) entry.
    private static func trackedChanges(_ token: String, rest tokens: inout ArraySlice<String>) -> [FileChange] {
        switch token.first {
        case "1":
            guard let fields = entryFields(token, count: 9) else { return [] }
            return changes(xy: fields[1], path: String(fields[8]), oldPath: nil)
        case "2":
            // The original path follows as its own NUL-separated field.
            let oldPath = tokens.popFirst()
            guard let fields = entryFields(token, count: 10) else { return [] }
            return changes(xy: fields[1], path: String(fields[9]), oldPath: oldPath)
        default:
            guard let fields = entryFields(token, count: 11) else { return [] }
            return [FileChange(path: String(fields[10]), kind: .conflicted)]
        }
    }

    /// Splits an entry into its space-separated fields, the last one being the path, which may hold spaces.
    private static func entryFields(_ token: String, count: Int) -> [Substring]? {
        let fields = token.split(separator: " ", maxSplits: count - 1, omittingEmptySubsequences: false)
        return fields.count == count ? fields : nil
    }

    private static func applyHeader(_ line: String, to snapshot: inout StatusSnapshot) {
        let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "#" else { return }
        let value = String(parts[2])
        switch parts[1] {
        case "branch.oid":
            snapshot.head = value == "(initial)" ? nil : value
        case "branch.head":
            snapshot.branch = value == "(detached)" ? nil : value
        case "branch.upstream":
            snapshot.upstream = value
        case "branch.ab":
            for count in value.split(separator: " ") {
                if count.hasPrefix("+"), let number = Int(count.dropFirst()) {
                    snapshot.ahead = number
                } else if count.hasPrefix("-"), let number = Int(count.dropFirst()) {
                    snapshot.behind = number
                }
            }
        default:
            break
        }
    }

    private static func recordPath(_ token: String) -> String? {
        let path = token.dropFirst(2)
        return path.isEmpty ? nil : String(path)
    }

    private static func changes(xy: Substring, path: String, oldPath: String?) -> [FileChange] {
        guard xy.count == 2, let index = xy.first, let workTree = xy.last else { return [] }
        let sides = [(index, true), (workTree, false)]
        return sides.compactMap { code, isStaged in
            guard let kind = changeKind(code) else { return nil }
            let renameSource = kind == .renamed || kind == .copied ? oldPath : nil
            return FileChange(path: path, oldPath: renameSource, kind: kind, isStaged: isStaged)
        }
    }

    private static func changeKind(_ code: Character) -> FileChangeKind? {
        switch code {
        case ".": nil
        case "A": .added
        case "D": .deleted
        case "R": .renamed
        case "C": .copied
        case "U": .conflicted
        default: .modified
        }
    }
}
