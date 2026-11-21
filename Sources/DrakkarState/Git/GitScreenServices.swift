import DrakkarModel
import DrakkarServices
import Foundation

/// The services the Git screens use besides the project's `GitClient`.
///
/// The composition root passes the machine's `HostGitClient` and `HostProjectFiles`; tests pass fakes.
package struct GitScreenServices: Sendable {
    /// Messages, config, tracked files, counts over a range, upstreams and remotes.
    package var details: any GitDetails
    /// Contents of files git does not track yet.
    package var files: any FileReader

    package init(details: any GitDetails, files: any FileReader) {
        self.details = details
        self.files = files
    }
}

/// A changed file with its line counts, as the Git screens list it.
package struct GitFileEntry: Sendable, Hashable, Identifiable {
    package var id: String { path }
    /// Path relative to the repository root.
    package var path: String
    /// Previous path of a renamed or copied file.
    package var oldPath: String?
    package var kind: FileChangeKind
    /// `nil` for binary files.
    package var additions: Int?
    /// `nil` for binary files.
    package var deletions: Int?

    package init(path: String, oldPath: String? = nil, kind: FileChangeKind, additions: Int?, deletions: Int?) {
        self.path = path
        self.oldPath = oldPath
        self.kind = kind
        self.additions = additions
        self.deletions = deletions
    }

    /// The counts of a parsed diff; binary files have none.
    package init(diff: FileDiff) {
        let lines = diff.hunks.flatMap(\.lines)
        self.init(
            path: diff.change.path,
            oldPath: diff.change.oldPath,
            kind: diff.change.kind,
            additions: diff.isBinary ? nil : lines.count { $0.kind == .added },
            deletions: diff.isBinary ? nil : lines.count { $0.kind == .removed }
        )
    }

    /// The counts git gave with a changed file; binary files have none.
    /// The entry of `change`, its paths behind `prefix`: a project's folder in a folder of several.
    init(change: FileChange, prefix: String) {
        self.init(change: change)
        path = prefix + path
        oldPath = oldPath.map { prefix + $0 }
    }

    package init(change: FileChange) {
        self.init(
            path: change.path,
            oldPath: change.oldPath,
            kind: change.kind,
            additions: change.additions,
            deletions: change.deletions
        )
    }

    /// The tooltip of the file's row: `Deleted · 12 lines` for a deleted file, `nil` for other changes.
    package var deletedHint: String? {
        kind == .deleted ? ReviewNaming.deletedHint(lines: deletions) : nil
    }

    /// The file name: `session.py`.
    package var name: String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// The folder of the file without a trailing slash, empty at the root: `daemon`.
    package var folder: String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }
}

/// The text of a file the diff views show next to a diff.
package struct GitFileText: Sendable, Hashable {
    /// The file's lines, `nil` when it is binary, too large or gone.
    package var lines: [String]?

    /// Files larger than this are shown as hunks only.
    package static let byteLimit = 2_000_000

    /// Splits `data` into lines the way git counts them; binary or oversized data gives none.
    package init(data: Data?) {
        guard let data, data.count <= Self.byteLimit, !data.contains(0), let text = String(data: data, encoding: .utf8)
        else {
            lines = nil
            return
        }
        var lines = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { line in
            String(Substring(line.last == UInt8(ascii: "\r") ? line.dropLast() : line))
        }
        if lines.last == "" { lines.removeLast() }
        self.lines = lines
    }
}

extension FileDiff {
    /// A diff that adds every line of `lines`: a file git does not track yet.
    package static func untracked(path: String, lines: [String]?) -> FileDiff {
        let change = FileChange(path: path, kind: .untracked, additions: lines?.count, deletions: 0)
        guard let lines, !lines.isEmpty else { return FileDiff(change: change, hunks: [], isBinary: lines == nil) }
        let added = lines.enumerated().map { index, text in
            DiffLine(kind: .added, text: text, oldNumber: nil, newNumber: index + 1)
        }
        let hunk = Hunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: lines.count, header: "", lines: added)
        return FileDiff(change: change, hunks: [hunk])
    }
}

/// Short forms of git values for people.
package enum GitText {
    /// The hint of a branch another worktree has checked out, which can't be checked out here.
    package static let heldByAnotherWorktree = "Checked out in another worktree; git keeps a branch in one place"

    /// The first seven characters of a hash, as git prints it.
    package static func short(_ hash: String) -> String {
        String(hash.prefix(7))
    }

    /// `1 commit`, `3 commits`.
    package static func count(_ number: Int, _ word: String) -> String {
        "\(number) \(word)\(number == 1 ? "" : "s")"
    }

    /// One line for people about an error from git or a git service.
    package static func message(of error: any Error) -> String {
        ProjectStore.message(of: error)
    }

    /// The remote and branch of a remote branch such as `origin/feature/x`, split by the known
    /// remotes; a name no remote matches keeps it whole as the branch.
    package static func remoteBranch(_ name: String, remotes: [String]) -> UpstreamRef {
        GitParser.remoteBranch(name, remotes: remotes) ?? UpstreamRef(remote: "", branch: name)
    }
}

/// A parent's group of a merge commit in the Git log: `Changes to f09ecfa build: Package.swift with GhosttyKit`
/// and the files the merge brought on top of that parent.
package struct MergeParentFiles: Sendable, Hashable {
    /// The parent's full hash.
    package var hash: String
    /// The first line of the parent's message.
    package var subject: String
    /// The files, their paths from the window's folder.
    package var files: [GitFileEntry]
}
