import DrakkarCore
import Foundation

/// Reads of a repository the Git screens need that ``GitClient`` does not offer yet.
///
/// The composition root implements it on the git CLI and the file system; tests pass a fake.
package protocol GitReads: Sendable {
    /// Returns the full message of a commit: subject, blank line, body.
    ///
    /// - Throws: `GitError` when git fails.
    func message(of commit: String, in repository: URL) async throws -> String

    /// Returns `user.name` from git's config, `nil` when it is not set.
    func userName(in repository: URL) async -> String?

    /// Returns the paths git tracks, relative to the repository root.
    ///
    /// - Throws: `GitError` when git fails.
    func trackedFiles(in repository: URL) async throws -> [String]

    /// Returns at most `limit` bytes of a file in the working tree, `nil` when it cannot be read.
    func workingFile(_ path: String, in repository: URL, limit: Int) async -> Data?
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

    /// The remote and branch of an upstream such as `origin/feature/x`.
    package static func splitUpstream(_ upstream: String) -> (remote: String, branch: String) {
        guard let slash = upstream.firstIndex(of: "/") else { return ("origin", upstream) }
        return (String(upstream[..<slash]), String(upstream[upstream.index(after: slash)...]))
    }
}
