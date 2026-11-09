#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Arguments whose output the parsers in `DrakkarCore/Git` read.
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

    /// Options after the diff command that `GitParser.changedFiles(_:)` reads.
    static let changedFilesArguments = ["--raw"] + numstatArguments

    /// Options of `git log` over named commits that `GitParser.changedFilesByCommit(_:)` reads: each commit
    /// alone with its parents, a merge against its first parent, a root commit against the empty tree.
    static let commitsChangedFilesArguments =
        [
            "--no-walk", "--root", "--diff-merges=first-parent", "--no-show-signature", "--no-color",
            "--format=%x01%H %P",
        ] + changedFilesArguments
}
