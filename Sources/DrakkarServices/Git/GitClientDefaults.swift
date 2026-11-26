import DrakkarModel
import Foundation

/// What the fakes of `GitDetails` leave out.
extension GitDetails {
    /// None: details without a combined diff, such as test fakes, show a merge's files against its first parent.
    package func mergeChanges(of merge: String, in repository: URL) async throws -> MergeCommitChanges {
        MergeCommitChanges(own: [], parents: [])
    }
}

// What the many fakes of `GitClient` leave out. Only modules that import this one see it: the host's git
// and `HostGitClient` implement every method themselves, so none of these can stand in for a call to git.
extension GitClient {
    /// None: clients without a stash, such as test fakes, never left one.
    package func mergeStashes(in repository: URL) async throws -> [MergeStash] { [] }

    /// No links: clients without a tree listing, such as test fakes, see plain files.
    package func symbolicLinks(_ paths: [String], at revision: String, in repository: URL) async throws
        -> Set<String>
    { [] }

    /// No reflog: clients without one, such as test fakes, never show a commit made in a copy.
    package func headReflog(depth: Int, in repository: URL) async throws -> [ReflogEntry] { [] }

    /// No reflog: clients without one, such as test fakes, never saw a branch renamed.
    package func renames(of name: String, in repository: URL) async throws -> [BranchRename] { [] }

    /// The commit of `name` as its merge base with itself: clients without a cheaper way, such as test fakes.
    package func revision(_ name: String, in repository: URL) async throws -> String? {
        try await mergeBase(name, name, in: repository)
    }

    /// Never joins: clients without `git merge-file`, such as test fakes, report every overlap.
    package func mergeFile(current: URL, base: URL, other: URL, in repository: URL) async throws -> Data? { nil }

    /// Keeps `current` as it is: clients without `git merge-file`, such as test fakes, join nothing.
    package func joinFile(current: URL, base: URL, other: URL, labels: [String], in repository: URL) async throws
        -> Data
    {
        try Data(contentsOf: current)
    }

    /// Returns the changes of the parsed diff: clients without a cheaper way, such as test fakes, read it.
    package func changedFiles(_ target: DiffTarget, in repository: URL) async throws -> [FileChange] {
        try await diff(target, paths: [], contextLines: 0, in: repository).map(\.change)
    }

    /// None: clients without a listing, such as test fakes, see no untracked files to copy.
    package func untrackedPaths(matching patterns: [String], in repository: URL) async throws -> [String] { [] }

    /// None: clients without `check-ignore`, such as test fakes, ignore nothing.
    package func ignoredPaths(_ paths: [String], in repository: URL) async throws -> [String] { [] }

    /// None: clients without `check-ignore`, such as test fakes, ignore nothing.
    package func ignoreRule(of path: String, in repository: URL) async throws -> IgnoreRule? { nil }

    /// Not written: clients without ignore files, such as test fakes, have none to add to.
    package func ignore(_ path: String, isFolder: Bool, in file: IgnoreFile, repository: URL) async throws
        -> IgnoreOutcome
    {
        .failed(file: repository, reason: "there is no ignore file here")
    }

    /// Already in: clients without merge or rebase, such as test fakes, take nothing in.
    package func integrate(_ mode: PullMode, _ target: String, in repository: URL) async throws
        -> IntegrationOutcome
    { .upToDate }

    /// Nothing to apply: clients without cherry-pick, such as test fakes, apply nothing.
    package func cherryPick(_ commit: String, in repository: URL) async throws -> CherryPickOutcome { .empty }

    /// None: clients without a listing, such as test fakes, track nothing under a path.
    package func trackedFiles(under paths: [String], in repository: URL) async throws -> [String] { [] }
}
