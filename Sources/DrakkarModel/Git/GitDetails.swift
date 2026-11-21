#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Reads of a repository the Git screens need beyond ``GitClient``: messages, config, files,
/// counts over a range, upstreams and remotes.
///
/// A protocol of its own so that the many `GitClient` fakes stay as they are; the host's git implements
/// both. Paths are relative to the working copy's root.
package protocol GitDetails: Sendable {
    /// Returns the full message of a commit: subject, blank line, body.
    func commitMessage(of commit: String, in repository: URL) async throws -> String

    /// Returns the names of the branches that hold `commit`: `HEAD` first when the checked-out commit holds it,
    /// then local branches (`main`) and remote branches (`origin/main`) in git's order, without a remote's `HEAD`.
    func branches(containing commit: String, in repository: URL) async throws -> [String]

    /// Returns `user.name` from git's config, `nil` when it is not set.
    func userName(in repository: URL) async throws -> String?

    /// Returns `user.email` from git's config, `nil` when it is not set.
    func userEmail(in repository: URL) async throws -> String?

    /// Returns the paths git tracks.
    func trackedFiles(in repository: URL) async throws -> [String]

    /// Returns line counts per file from the fork point of `base` and `tip` to `tip` (`base...tip`).
    func numstat(from base: String, to tip: String, in repository: URL) async throws -> [DiffStat]

    /// Returns the files the commits of `tip` that no remote-tracking branch has change together, as a push of a
    /// branch without an upstream sends them: one diff from where those commits start, so a line added and
    /// removed again counts as nothing; after a merge of something pushed, from the pushed commit that holds the
    /// other starts, without what the merge brought.
    ///
    /// `nil` when they start from several commits none of which holds the others: there is no one diff, and
    /// each commit's files are to be added up.
    func unpushedChangedFiles(of tip: String, in repository: URL) async throws -> [FileChange]?

    /// Returns the commits of `tip` that no remote-tracking branch has, oldest first and merges left out: those whose
    /// files add up to what a push sends when ``unpushedChangedFiles(of:in:)`` is `nil`.
    func unpushedCommits(of tip: String, in repository: URL) async throws -> [String]

    /// Returns the files of the merge commit `merge`: those it changed against every parent, and against each parent.
    func mergeChanges(of merge: String, in repository: URL) async throws -> MergeCommitChanges

    /// Returns the files each of `commits` changes, with its first parent, by hash, read with one git process: a merge
    /// against its first parent, a root commit against the empty tree, as ``GitClient/changedFiles(_:in:)`` shows one
    /// commit.
    func changedFiles(ofCommits commits: [String], in repository: URL) async throws -> [String: CommitChanges]

    /// Returns what the commits of each span did to its paths together: the diff from the span's base, the empty
    /// tree when it has none, to its tip, read with a git process per span, one after another; cancelling stops the
    /// read under way.
    func changedFiles(over spans: [CommitSpan: [String]], in repository: URL) async throws
        -> [CommitSpan: [FileChange]]

    /// Returns the remote and remote branch `branch` pushes to, `nil` when it has no upstream.
    func upstream(of branch: String, in repository: URL) async throws -> UpstreamRef?

    /// Returns the names of the configured remotes.
    func remotes(in repository: URL) async throws -> [String]

    /// Returns the remote `branch` pushes to when it is set apart from the upstream's:
    /// `branch.<name>.pushRemote`, else `remote.pushDefault`; `nil` when neither is set.
    func pushRemote(of branch: String, in repository: URL) async throws -> String?

    /// Returns `push.default` (`simple`, `current`, `upstream`…), `nil` when it is not set.
    func pushDefault(in repository: URL) async throws -> String?

    /// Returns what `branch` was created from, as its oldest reflog entry says (`origin/main`); `nil` when the
    /// reflog does not reach back that far.
    func createdFrom(_ branch: String, in repository: URL) async throws -> String?
}
