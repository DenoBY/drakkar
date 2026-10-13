import DrakkarCore
import Foundation

/// Arguments that match the parsers in `DrakkarCore/Git`, and the two decoders Core does not have yet.
///
/// `for-each-ref` and `push --porcelain` are decoded here until their parsers move to Core.
enum GitOutput {
    /// Arguments that `GitParser.status(_:)` reads.
    static let statusArguments = ["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"]

    /// Arguments that `GitParser.worktrees(_:)` reads.
    static let worktreeArguments = ["worktree", "list", "--porcelain", "-z"]

    /// Arguments that `GitParser.mergeTree(_:)` reads; messages are kept to name every conflicted path.
    static let mergeTreeArguments = ["merge-tree", "--write-tree", "--name-only", "-z"]

    /// Options after the diff command that `GitParser.unifiedDiff(_:wordDiff:)` reads.
    ///
    /// External diff tools, text conversion and `diff.noprefix` in the user's config
    /// would change the output, so each is switched off explicitly.
    static func unifiedDiffArguments(contextLines: Int) -> [String] {
        [
            "--no-color", "--no-ext-diff", "--no-textconv", "--find-renames",
            "--src-prefix=a/", "--dst-prefix=b/", "-U\(contextLines)",
        ]
    }

    /// Options after the diff command that `GitParser.numstat(_:)` reads.
    static let numstatArguments = ["--numstat", "-z", "--no-ext-diff", "--no-textconv", "--find-renames"]

    // MARK: - Refs

    /// Arguments that `refs(_:)` reads.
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

    // MARK: - Helpers

    static func fields(_ data: Data, separator: UInt8) -> [String] {
        data.split(separator: separator).map(\.lossyUTF8)
    }

    /// Strips `refs/heads/`, `refs/remotes/` or `refs/tags/`.
    static func shortName(_ ref: String) -> String {
        for prefix in ["refs/heads/", "refs/remotes/", "refs/tags/"] where ref.hasPrefix(prefix) {
            return String(ref.dropFirst(prefix.count))
        }
        return ref
    }
}
