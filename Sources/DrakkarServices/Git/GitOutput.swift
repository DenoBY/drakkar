import DrakkarCore
import Foundation

/// Decoding of machine-readable git output for `CLIGitClient`.
///
/// Git output parsers belong to `DrakkarCore/Git`. Until they land, each function here
/// carries a minimal interim parser; when Core has one, the body becomes a call to it and
/// the client keeps calling these names.
enum GitOutput {
    // MARK: - Status

    /// Arguments after `git status` that `status(_:)` expects.
    static let statusArguments = ["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"]

    static func status(_ data: Data) -> StatusSnapshot {
        var snapshot = StatusSnapshot(branch: nil, head: nil)
        var tokens = fields(data, separator: 0)[...]
        while let token = tokens.popFirst() {
            if token.hasPrefix("# ") {
                readStatusHeader(token, into: &snapshot)
                continue
            }
            let kind = token.first
            switch kind {
            case "1", "2", "u":
                let columns = kind == "1" ? 9 : (kind == "2" ? 10 : 11)
                let parts = token.split(separator: " ", maxSplits: columns - 1, omittingEmptySubsequences: false)
                guard parts.count == columns else { continue }
                let xy = Array(parts[1])
                let path = String(parts[columns - 1])
                let oldPath = kind == "2" ? tokens.popFirst() : nil
                guard xy.count == 2 else { continue }
                let staged = xy[0] != "."
                let code = kind == "u" ? "U" : (staged ? xy[0] : xy[1])
                snapshot.changes.append(
                    FileChange(path: path, oldPath: oldPath, kind: changeKind(code), isStaged: staged && kind != "u")
                )
            case "?":
                snapshot.changes.append(FileChange(path: String(token.dropFirst(2)), kind: .untracked))
            default:
                continue
            }
        }
        return snapshot
    }

    private static func readStatusHeader(_ line: String, into snapshot: inout StatusSnapshot) {
        let parts = line.dropFirst(2).split(separator: " ", maxSplits: 1)
        guard parts.count == 2 else { return }
        let value = String(parts[1])
        switch parts[0] {
        case "branch.oid": snapshot.head = value == "(initial)" ? nil : value
        case "branch.head": snapshot.branch = value == "(detached)" ? nil : value
        case "branch.upstream": snapshot.upstream = value
        case "branch.ab":
            let counts = value.split(separator: " ").compactMap { Int($0.dropFirst()) }
            if counts.count == 2 {
                snapshot.ahead = counts[0]
                snapshot.behind = counts[1]
            }
        default: break
        }
    }

    private static func changeKind(_ code: Character) -> FileChangeKind {
        switch code {
        case "A": .added
        case "D": .deleted
        case "R": .renamed
        case "C": .copied
        case "U": .conflicted
        default: .modified
        }
    }

    // MARK: - Numstat

    /// Decodes `git diff --numstat -z`; renames are keyed by the new path.
    static func numstat(_ data: Data) -> [String: LineCounts] {
        var result: [String: LineCounts] = [:]
        var tokens = fields(data, separator: 0)[...]
        while let token = tokens.popFirst() {
            let parts = token.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            var path = String(parts[2])
            if path.isEmpty {
                _ = tokens.popFirst()
                path = tokens.popFirst() ?? ""
            }
            guard !path.isEmpty else { continue }
            result[path] = LineCounts(additions: Int(parts[0]), deletions: Int(parts[1]))
        }
        return result
    }

    // MARK: - Log

    /// Arguments after `git log` that `log(_:)` expects.
    static let logArguments = [
        "-z", "--topo-order", "--decorate=full", "--no-show-signature", "--no-color",
        "--format=%H%x1f%P%x1f%an%x1f%ae%x1f%aI%x1f%D%x1f%s",
    ]

    static func log(_ data: Data) -> [Commit] {
        fields(data, separator: 0).compactMap { record in
            let parts = record.split(separator: "\u{1f}", maxSplits: 6, omittingEmptySubsequences: false)
            guard parts.count == 7, let date = try? Date(String(parts[4]), strategy: .iso8601) else { return nil }
            return Commit(
                hash: String(parts[0]),
                parents: parts[1].split(separator: " ").map(String.init),
                author: String(parts[2]),
                email: String(parts[3]),
                date: date,
                subject: String(parts[6]),
                refs: decorations(String(parts[5]))
            )
        }
    }

    /// Decodes `%D` printed with `--decorate=full`.
    static func decorations(_ text: String) -> [Ref] {
        text.components(separatedBy: ", ").compactMap { part in
            var name = part.trimmingCharacters(in: .whitespaces)
            if name == "HEAD" { return Ref(name: "HEAD", kind: .head) }
            let isHead = name.hasPrefix("HEAD -> ")
            if isHead { name.removeFirst("HEAD -> ".count) }
            if name.hasPrefix("tag: ") {
                return Ref(name: shortName(String(name.dropFirst("tag: ".count))), kind: .tag)
            }
            if name.hasPrefix("refs/remotes/") {
                return name.hasSuffix("/HEAD") ? nil : Ref(name: shortName(name), kind: .remote)
            }
            guard !name.isEmpty else { return nil }
            return Ref(name: shortName(name), kind: isHead ? .head : .local)
        }
    }

    // MARK: - Refs

    /// Arguments that `refs(_:)` expects.
    static let refsArguments = [
        "for-each-ref",
        "--format=%(refname)%1f%(objectname)%1f%(*objectname)%1f%(upstream:short)%1f%(HEAD)%1f%(committerdate:unix)",
        "refs/heads", "refs/remotes", "refs/tags",
    ]

    static func refs(_ data: Data) -> [BranchRef] {
        fields(data, separator: UInt8(ascii: "\n")).compactMap { line in
            let parts = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 6 else { return nil }
            let fullName = parts[0]
            let kind: Ref.Kind
            if fullName.hasPrefix("refs/heads/") {
                kind = .local
            } else if fullName.hasPrefix("refs/remotes/") {
                guard !fullName.hasSuffix("/HEAD") else { return nil }
                kind = .remote
            } else {
                kind = .tag
            }
            return BranchRef(
                name: shortName(fullName),
                fullName: fullName,
                kind: kind,
                target: parts[2].isEmpty ? parts[1] : parts[2],
                upstream: parts[3].isEmpty ? nil : parts[3],
                isCurrent: parts[4] == "*",
                date: TimeInterval(parts[5]).map(Date.init(timeIntervalSince1970:))
            )
        }
    }

    // MARK: - Worktrees

    /// Arguments that `worktrees(_:)` expects.
    static let worktreeArguments = ["worktree", "list", "--porcelain", "-z"]

    static func worktrees(_ data: Data) -> [Worktree] {
        var result: [Worktree] = []
        var current: Worktree?
        for token in fields(data, separator: 0, keepEmpty: true) {
            if token.isEmpty {
                if let current { result.append(current) }
                current = nil
                continue
            }
            let parts = token.split(separator: " ", maxSplits: 1)
            let value = parts.count > 1 ? String(parts[1]) : ""
            if parts.first == "worktree" {
                current = Worktree(path: URL(filePath: value, directoryHint: .isDirectory), head: nil, branch: nil)
            } else if let attribute = parts.first {
                current.map { current = readWorktreeAttribute(String(attribute), value, into: $0) }
            }
        }
        if let current { result.append(current) }
        return result
    }

    private static func readWorktreeAttribute(_ name: String, _ value: String, into worktree: Worktree) -> Worktree {
        var worktree = worktree
        switch name {
        case "HEAD": worktree.head = value
        case "branch": worktree.branch = shortName(value)
        case "bare": worktree.isBare = true
        case "locked": worktree.isLocked = true
        case "prunable": worktree.isPrunable = true
        default: break
        }
        return worktree
    }

    // MARK: - Merge tree

    /// Arguments after `git merge-tree` that `mergeTree(_:)` expects.
    static let mergeTreeArguments = ["merge-tree", "--write-tree", "--name-only", "-z", "--no-messages"]

    /// Decodes merge-tree output; `conflicted` is its exit status 1.
    static func mergeTree(_ data: Data, conflicted: Bool) -> MergeCheck {
        let tokens = fields(data, separator: 0, keepEmpty: true)
        let tree = tokens.first ?? ""
        guard conflicted else { return .clean(tree: tree) }
        var paths: [String] = []
        for path in tokens.dropFirst() {
            if path.isEmpty { break }
            if !paths.contains(path) { paths.append(path) }
        }
        return .conflicted(paths: paths)
    }

    // MARK: - Push

    /// Reads the rejection from `git push --porcelain`, `nil` when every ref went through.
    static func pushRejection(_ data: Data) -> PushRejection? {
        for line in fields(data, separator: UInt8(ascii: "\n")) where line.hasPrefix("!\t") {
            let summary = line.split(separator: "\t").last.map(String.init) ?? ""
            if summary.contains("stale info") { return .staleLease }
            if summary.hasPrefix("[remote rejected]") {
                return .remote(reason: reasonInParentheses(summary))
            }
            return .needsUpdate
        }
        return nil
    }

    private static func reasonInParentheses(_ summary: String) -> String {
        guard let open = summary.firstIndex(of: "("), let close = summary.lastIndex(of: ")"), open < close else {
            return summary
        }
        return String(summary[summary.index(after: open)..<close])
    }

    // MARK: - Unified diff

    /// Arguments that `unifiedDiff(_:)` expects after the diff command.
    static func unifiedDiffArguments(contextLines: Int) -> [String] {
        [
            "--no-color", "--no-ext-diff", "--no-textconv", "--find-renames",
            "--src-prefix=a/", "--dst-prefix=b/", "-U\(contextLines)",
        ]
    }

    static func unifiedDiff(_ data: Data) -> [FileDiff] {
        var reader = UnifiedDiffReader()
        for line in data.lossyUTF8.split(separator: "\n", omittingEmptySubsequences: false) {
            reader.read(String(line))
        }
        return reader.finish()
    }

    // MARK: - Helpers

    static func fields(_ data: Data, separator: UInt8, keepEmpty: Bool = false) -> [String] {
        data.split(separator: separator, omittingEmptySubsequences: !keepEmpty).map(\.lossyUTF8)
    }

    /// Strips `refs/heads/`, `refs/remotes/` or `refs/tags/`.
    static func shortName(_ ref: String) -> String {
        for prefix in ["refs/heads/", "refs/remotes/", "refs/tags/"] where ref.hasPrefix(prefix) {
            return String(ref.dropFirst(prefix.count))
        }
        return ref
    }
}

/// Line-by-line reader of `git diff` patches, without word diff.
private struct UnifiedDiffReader {
    private var files: [FileDiff] = []
    private var file: FileDiff?
    private var hunk: Hunk?
    private var oldLine = 0
    private var newLine = 0

    mutating func read(_ line: String) {
        if line.hasPrefix("diff --git ") {
            closeFile()
            file = FileDiff(change: FileChange(path: Self.pathFromHeader(line), kind: .modified), hunks: [])
            return
        }
        guard file != nil else { return }
        if hunk != nil, let marker = line.first, " +-\\".contains(marker) {
            readHunkLine(line, marker: marker)
            return
        }
        if line.hasPrefix("@@ ") {
            closeHunk()
            hunk = Self.hunkHeader(line)
            oldLine = hunk?.oldStart ?? 0
            newLine = hunk?.newStart ?? 0
        } else if line.hasPrefix("new file mode") {
            file?.change.kind = .added
        } else if line.hasPrefix("deleted file mode") {
            file?.change.kind = .deleted
        } else if line.hasPrefix("rename from ") {
            file?.change.kind = .renamed
            file?.change.oldPath = String(line.dropFirst("rename from ".count))
        } else if line.hasPrefix("rename to ") {
            file?.change.path = String(line.dropFirst("rename to ".count))
        } else if line.hasPrefix("Binary files ") {
            file?.isBinary = true
        } else if line.hasPrefix("+++ b/") {
            file?.change.path = Self.trimmingTab(String(line.dropFirst("+++ b/".count)))
        }
    }

    mutating func finish() -> [FileDiff] {
        closeFile()
        return files
    }

    private mutating func readHunkLine(_ line: String, marker: Character) {
        let text = String(line.dropFirst())
        switch marker {
        case "+":
            hunk?.lines.append(DiffLine(kind: .added, text: text, oldNumber: nil, newNumber: newLine))
            newLine += 1
        case "-":
            hunk?.lines.append(DiffLine(kind: .removed, text: text, oldNumber: oldLine, newNumber: nil))
            oldLine += 1
        case " ":
            hunk?.lines.append(DiffLine(kind: .context, text: text, oldNumber: oldLine, newNumber: newLine))
            oldLine += 1
            newLine += 1
        default:
            break
        }
    }

    private mutating func closeHunk() {
        if let hunk { file?.hunks.append(hunk) }
        hunk = nil
    }

    private mutating func closeFile() {
        closeHunk()
        if let file {
            var counted = file
            let lines = file.hunks.flatMap(\.lines)
            counted.change.additions = lines.count { $0.kind == .added }
            counted.change.deletions = lines.count { $0.kind == .removed }
            files.append(counted)
        }
        file = nil
    }

    private static func pathFromHeader(_ line: String) -> String {
        guard let range = line.range(of: " b/", options: .backwards) else { return "" }
        return String(line[range.upperBound...])
    }

    private static func trimmingTab(_ path: String) -> String {
        path.hasSuffix("\t") ? String(path.dropLast()) : path
    }

    private static func hunkHeader(_ line: String) -> Hunk? {
        let parts = line.split(separator: "@@", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        let ranges = parts[1].split(separator: " ")
        guard ranges.count == 2 else { return nil }
        let old = Self.range(ranges[0].dropFirst())
        let new = Self.range(ranges[1].dropFirst())
        let header = parts.count > 2 ? parts[2].trimmingCharacters(in: .whitespaces) : ""
        return Hunk(
            oldStart: old.start,
            oldCount: old.count,
            newStart: new.start,
            newCount: new.count,
            header: header,
            lines: []
        )
    }

    private static func range(_ text: Substring) -> (start: Int, count: Int) {
        let numbers = text.split(separator: ",").map { Int($0) ?? 0 }
        return (numbers.first ?? 0, numbers.count > 1 ? numbers[1] : 1)
    }
}
