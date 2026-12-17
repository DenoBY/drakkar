#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Git operations on a repository folder.
///
/// Every method takes the working copy to run in: the main checkout or a worktree.
/// Paths in arguments and results are relative to that working copy's root.
/// Methods throw `GitError`, or `CancellationError` when the task is cancelled.
package protocol GitClient: Sendable {
    // MARK: - Repository

    /// Returns the root of the working copy that contains `folder`, `nil` outside a repository.
    func repositoryRoot(containing folder: URL) async throws -> URL?

    /// Creates an empty repository in `folder` (`git init`, no commit).
    func initRepository(at folder: URL) async throws

    /// Returns true when HEAD points to a commit.
    func hasCommits(in repository: URL) async throws -> Bool

    /// Returns the absolute path of a file inside the git directory, such as `info/exclude`.
    ///
    /// Shared files resolve to the main repository's git directory even from a worktree.
    func gitPath(_ path: String, in repository: URL) async throws -> URL

    // MARK: - Status and diff

    /// Returns the branch and changed files of the working copy, untracked files included.
    func status(in repository: URL) async throws -> StatusSnapshot

    /// Returns the diff of `target`, limited to `paths` when not empty.
    /// - Parameters:
    ///   - target: What to compare.
    ///   - paths: Paths to include, all when empty.
    ///   - contextLines: Unchanged lines around each change.
    ///   - repository: The working copy.
    /// - Returns: One entry per changed file, in git's order.
    /// - Throws: `GitError`.
    func diff(_ target: DiffTarget, paths: [String], contextLines: Int, in repository: URL) async throws -> [FileDiff]

    /// Returns added and removed line counts per file for `target`.
    func numstat(_ target: DiffTarget, paths: [String], in repository: URL) async throws -> [DiffStat]

    /// Returns the files `target` changes with their kind and line counts, without reading the patch.
    func changedFiles(_ target: DiffTarget, in repository: URL) async throws -> [FileChange]

    /// Returns the best common ancestor of two revisions, `nil` when they share no history.
    func mergeBase(_ first: String, _ second: String, in repository: URL) async throws -> String?

    /// Returns how many commits `revisions` selects (`git rev-list --count`), such as `main..HEAD`.
    func commitCount(_ revisions: String, in repository: URL) async throws -> Int

    /// Returns the branch a remote's `HEAD` points to, without the remote: `main` for `origin/HEAD`.
    ///
    /// A remote added by hand has no `HEAD` recorded; then the remote's `main`, else its `master`, stands
    /// in, and only when the remote has neither, the local `main`, else `master`. `nil` when none is.
    func defaultBranch(remote: String, in repository: URL) async throws -> String?

    // MARK: - History

    /// Returns commits in topological order, children before parents.
    func log(_ query: LogQuery, in repository: URL) async throws -> [Commit]

    /// Returns local branches, remote branches and tags.
    func refs(in repository: URL) async throws -> [BranchRef]

    /// Returns a file's bytes at `revision`, `nil` when the file does not exist there.
    func fileContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data?

    /// Returns at most `limit` bytes of a file at `revision`, `nil` when the file does not exist there: a
    /// file past `limit` comes cut, which tells a reader that shows no more that it is too large.
    func fileContents(_ path: String, at revision: Revision, in repository: URL, readingAtMost limit: Int)
        async throws -> Data?

    /// Returns a file's bytes at `revision` as a checkout writes them to disk, through the path's eol
    /// and smudge filters; `nil` when the file does not exist there.
    ///
    /// Compare these, not ``fileContents(_:at:in:)``, with the file on disk: with `core.autocrlf` or
    /// `eol=crlf` the stored blob has `\n` where the disk has `\r\n`.
    func checkoutContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data?

    // MARK: - Changes

    /// Commits the working-tree state of `paths` and returns the new commit.
    ///
    /// Untracked and deleted paths are included. With empty `paths` the index is committed
    /// as it is; with `amend` and empty `paths` only the message of the last commit changes.
    /// An unmerged path that still holds conflict markers is refused before anything is staged. While a
    /// merge is in progress the commit concludes it, so `paths` must hold everything it staged.
    /// - Throws: `GitError.unresolvedConflicts`, `GitError.mergeInProgress`, or another `GitError`.
    func commit(message: String, paths: [String], amend: Bool, in repository: URL) async throws -> String

    /// Returns `paths` to how they are at `revision`, in the index and in the work tree.
    ///
    /// A path that `revision` does not have leaves the index and stays on disk as an untracked
    /// file, or is deleted from disk too with `deletingAdded`.
    /// - Parameters:
    ///   - paths: Paths to roll back; both paths of a rename.
    ///   - revision: `HEAD`, or a commit of the main branch for a workspace.
    ///   - deletingAdded: Also delete from disk the paths `revision` does not have.
    ///   - repository: The working copy.
    /// - Throws: `GitError`.
    func rollback(paths: [String], to revision: String, deletingAdded: Bool, in repository: URL) async throws

    /// Starts tracking untracked `paths`: `git add`.
    func add(paths: [String], in repository: URL) async throws

    /// Puts `contents` into the index as the staged version of `path`, a file the index has, keeping its
    /// mode; the work tree is left alone.
    ///
    /// `contents` are as on disk: they are cleaned as `git add` would clean the file.
    func stage(_ contents: Data, at path: String, in repository: URL) async throws

    // MARK: - Branches

    /// Creates `name` at `startPoint` (HEAD when `nil`) and optionally switches to it.
    ///
    /// The branch tracks a remote start point only of its own name (`feature-x` from `origin/feature-x`);
    /// from `origin/main` it gets no upstream, so its first push goes to a branch of its own name.
    func createBranch(_ name: String, at startPoint: String?, checkout: Bool, in repository: URL) async throws

    /// Switches to a local branch, or creates a tracking branch for a remote one (`origin/x`).
    func checkout(_ branch: String, track: Bool, in repository: URL) async throws

    /// Deletes a local branch; `force` also deletes it when it is not merged.
    func deleteBranch(_ name: String, force: Bool, in repository: URL) async throws

    /// Deletes the local branch `name`, merged or not, only while it points at `tip`, its config with it.
    ///
    /// - Parameters:
    ///   - name: The branch, a short name.
    ///   - tip: The commit the branch was seen at: a branch moved off it stays.
    ///   - repository: Any worktree of the repository.
    /// - Throws: `GitError.checkedOutElsewhere` when a worktree has `name` checked out; git's error when the
    ///   branch moved off `tip` or is gone.
    func deleteBranch(_ name: String, at tip: String, in repository: URL) async throws

    /// Renames a local branch (`git branch -m`).
    func renameBranch(_ name: String, to newName: String, in repository: URL) async throws

    /// Returns true when the local branch `name` exists.
    func branchExists(_ name: String, in repository: URL) async throws -> Bool

    /// Returns true when the remote-tracking branch `remote/name` exists.
    func remoteBranchExists(_ name: String, remote: String, in repository: URL) async throws -> Bool

    /// Returns how many commits are reachable from the local `branches` only: in no other local
    /// branch and no remote-tracking branch.
    func uniqueCommits(branches: [String], in repository: URL) async throws -> Int

    /// Returns the local branches merged into HEAD or into their own upstream, read with two git processes
    /// whatever the number of branches.
    func mergedBranches(in repository: URL) async throws -> MergedBranches

    /// Returns how many commits each of `refs` would take with it when all of `refs` are deleted: those it
    /// reaches and no other local or remote-tracking branch does. Commits two of them share count for both.
    ///
    /// - Parameters:
    ///   - refs: Full ref names of local and remote-tracking branches: `refs/heads/x`, `refs/remotes/origin/x`.
    ///   - repository: The working copy.
    /// - Returns: The count by full ref name, `0` for a ref whose commits other branches hold.
    /// - Throws: `GitError`.
    func lostCommits(deleting refs: [String], in repository: URL) async throws -> [String: Int]

    /// Returns the upstream the local branch `name` has in its config, `nil` when it has none.
    func tracking(of name: String, in repository: URL) async throws -> BranchTracking?

    /// Writes `tracking` as the upstream of the local branch `name` into its config, whether the remote branch
    /// exists or not.
    func setTracking(_ tracking: BranchTracking, of name: String, in repository: URL) async throws

    /// Returns the commits the local branch `name` pointed at, one per reflog entry, newest first: the
    /// last is where it was made. Empty when the reflog is off.
    func reflogTips(of name: String, in repository: URL) async throws -> [String]

    /// Returns the renames (`git branch -m`) that led to the local branch `name`, the latest first, as its
    /// reflog records them; empty when it records none or the reflog is off or expired.
    func renames(of name: String, in repository: URL) async throws -> [BranchRename]

    /// Returns HEAD's reflog of the worktree `repository`, newest first, up to `depth` entries; empty when
    /// it has none.
    func headReflog(depth: Int, in repository: URL) async throws -> [ReflogEntry]

    /// Returns the commit `name` points to; `nil` when it names none.
    func revision(_ name: String, in repository: URL) async throws -> String?

    /// Joins the changes from `base` to `other` into `current` line by line (`git merge-file -p`).
    ///
    /// - Returns: The joined text when no change overlaps, `nil` when some do.
    func mergeFile(current: URL, base: URL, other: URL, in repository: URL) async throws -> Data?

    /// Joins the changes from `base` to `other` into `current`, overlapping ones between conflict markers
    /// (`git merge-file -p -L … -L … -L …`).
    ///
    /// - Parameters:
    ///   - current: The file the changes join into.
    ///   - base: The version both sides changed from.
    ///   - other: The version whose changes join in.
    ///   - labels: The names the markers give `current`, `base` and `other`.
    ///   - repository: Where git runs.
    /// - Returns: The joined text, with markers where changes overlap.
    /// - Throws: When git cannot run or read a file.
    func joinFile(current: URL, base: URL, other: URL, labels: [String], in repository: URL) async throws -> Data

    // MARK: - Remotes

    /// Fetches all remotes and prunes deleted remote branches.
    func fetch(in repository: URL) async throws

    /// Clones the latest commit of `url` into `folder`, which must not exist yet, writing no files
    /// of it yet (`--no-checkout`); no submodules.
    ///
    /// - Parameters:
    ///   - url: The repository; it is passed after `--`, so it is never read as an option.
    ///   - folder: The new clone.
    /// - Throws: `GitError`.
    func cloneWithoutCheckout(_ url: String, into folder: URL) async throws

    /// How much the tree of `HEAD` in `repository` holds, read before its files are written.
    ///
    /// Git's listing is read as it comes and stopped as soon as it passes `limit`, so a tree of
    /// billions of entries costs no more than `limit` does.
    ///
    /// - Parameters:
    ///   - repository: The clone.
    ///   - limit: Where counting stops.
    /// - Returns: The size, or the first size past `limit`.
    /// - Throws: `GitError`.
    func treeSize(in repository: URL, stoppingPast limit: GitTreeSize) async throws -> GitTreeSize

    /// Writes the files of `HEAD` into a clone made without them.
    ///
    /// - Throws: `GitError`.
    func checkoutHead(in repository: URL) async throws

    /// Brings a remote branch into the current branch; uncommitted changes are stashed and put back.
    ///
    /// The pull's own merge or rebase that stops on conflicts is undone, changes put back, and nothing
    /// changes; one something else started meanwhile is left as it is.
    /// - Parameters:
    ///   - mode: Merge or rebase.
    ///   - source: The remote branch to bring in; the upstream when `nil`.
    ///   - repository: The working copy.
    /// - Returns: What became of the uncommitted changes: `keptInStash` when putting them back clashed
    ///   with what came in; the clashing files then hold conflict markers.
    /// - Throws: `GitError.updateConflicted` after an undone update, `GitError.mergeInProgress` or
    ///   `GitError.rebaseInProgress` when one was already going on, or another `GitError`.
    func pull(_ mode: PullMode, from source: UpstreamRef?, in repository: URL) async throws -> UncommittedRestore

    /// Brings the already fetched `upstream` into the current branch, with no network: a merge, or a rebase that
    /// moves a branch without commits of its own forward as a fast-forward.
    ///
    /// Uncommitted changes go into the stash only when they must: for a rebase that replays commits, any change
    /// to a tracked file; otherwise staged changes or changed files the update changes too. Untracked files stay
    /// where they are. The update's own merge or rebase that stops on conflicts is undone, changes put back, and
    /// nothing changes.
    /// - Parameters:
    ///   - mode: Merge or rebase.
    ///   - upstream: The remote-tracking branch, such as `origin/main`.
    ///   - repository: The working copy.
    /// - Returns: What became of the uncommitted changes, as for ``pull(_:from:in:)``.
    /// - Throws: `GitError.updateConflicted` after an undone update, `GitError.mergeInProgress` or
    ///   `GitError.rebaseInProgress` when one was already going on, or another `GitError`, such as git's refusal
    ///   to overwrite an untracked file.
    func update(_ mode: PullMode, onto upstream: String, in repository: URL) async throws -> UncommittedRestore

    /// Sends a branch to a remote.
    func push(_ request: PushRequest, in repository: URL) async throws

    /// Deletes the branch `name` on `remote` for everyone only while the remote has it at `tip`
    /// (`--force-with-lease`), its remote-tracking branch with it.
    ///
    /// - Parameters:
    ///   - name: The branch on the remote, a short name.
    ///   - remote: The remote, such as `origin`.
    ///   - tip: The commit the branch was seen at there: one pushed to since stays.
    ///   - repository: Any worktree of the repository.
    /// - Throws: `GitError.pushRejected(.staleLease)` when the branch moved on the remote or is gone there, another
    ///   `GitError.pushRejected` when the remote refuses; another `GitError`.
    func deleteRemoteBranch(_ name: String, remote: String, at tip: String, in repository: URL) async throws

    /// Fetches the branch `name` of `remote` into its remote-tracking branch and returns the commit it is at.
    ///
    /// - Returns: The commit; `nil` when the remote has no such branch, whose remote-tracking branch then goes.
    /// - Throws: `GitError` when the remote cannot be reached.
    func fetchRemoteBranch(_ name: String, remote: String, in repository: URL) async throws -> String?

    /// Returns true when `commit` is in the history of `revision` (`merge-base --is-ancestor`).
    func isAncestor(_ commit: String, of revision: String, in repository: URL) async throws -> Bool

    /// Returns the URL of a remote as configured (`git remote get-url`), `nil` when there is no such remote.
    func remoteURL(name: String, in repository: URL) async throws -> String?

    // MARK: - Merge

    /// Checks whether `branch` merges cleanly into `target` without touching any files.
    ///
    /// `conflictedPaths` is never empty when the merge would stop.
    func checkMerge(_ branch: String, into target: String, in repository: URL) async throws -> MergeTreeResult

    /// Returns true when `target` has the commits `revision` adds by their content: each one's patch
    /// (`git cherry`), or else every file they change as `revision` has it.
    ///
    /// Cherry-picks count so even when `target` changed their files again; a pick whose conflict was resolved
    /// with both sides does not.
    func holdsPatches(_ target: String, of revision: String, in repository: URL) async throws -> Bool

    /// Merges `branch` into the branch checked out in `repository`.
    ///
    /// `branch` may be a commit, the tip a dialog showed; `name` is the branch it is the tip of, for
    /// what the merge is called, such as the stash entry. Checks for conflicts first and changes nothing when
    /// there are any; `uncommitted` says what becomes of the folder's uncommitted changes. A merge that fails
    /// puts back what it stashed whatever `uncommitted` says.
    func merge(
        _ branch: String,
        named name: String,
        strategy: MergeStrategy,
        uncommitted: MergeUncommitted,
        in repository: URL
    ) async throws -> MergeOutcome

    /// Returns why a merge of `branch` into the branch checked out in `repository` puts the folder's
    /// uncommitted changes into the stash, as ``merge(_:named:strategy:uncommitted:in:)`` with `stashed` does.
    ///
    /// - Returns: The reason; `nil` when the merge leaves them where they are, there are none, or it stops on
    ///   a conflict before anything changes.
    func mergeStashReason(_ branch: String, in repository: URL) async throws -> MergeStashReason?

    /// Merges `branch` into the local branch `target`, checked out nowhere, without a working copy.
    ///
    /// git's trial merge writes the merged tree (`merge-tree --write-tree`), `commit-tree` makes the merge
    /// commit on `tip` and the branch, or the squash commit on `tip` alone, and `update-ref` moves `target`
    /// only from `tip`. Conflicts change nothing, as with ``merge(_:named:strategy:uncommitted:in:)``.
    ///
    /// - Parameters:
    ///   - branch: What goes in: a branch, named in git's default merge message, or the tip a dialog showed.
    ///   - target: The branch merged into, a short name.
    ///   - tip: The commit of `target` the merge was checked against.
    ///   - strategy: Merge commit or squash; a rebase needs `target` checked out.
    ///   - repository: Any worktree of the repository.
    /// - Returns: `merged` with the new commit of `target`, or the paths the merge would conflict on.
    /// - Throws: `GitError.checkedOutElsewhere` when a worktree has `target` checked out,
    ///   `GitError.rebaseNeedsCheckout` for a rebase, git's error when `target` moved off `tip`.
    func mergeWithoutCheckout(
        _ branch: String,
        into target: String,
        at tip: String,
        strategy: MergeStrategy,
        in repository: URL
    ) async throws -> MergeOutcome

    /// Puts back the uncommitted changes a merge set aside in the stash under `stash`.
    /// - Returns: `restored`, or `keptInStash` when they clash with the files now or are no longer
    ///   `stash@{0}`.
    func restoreUncommitted(_ stash: String, in repository: URL) async throws -> UncommittedRestore

    /// Moves `branch` back from `merged`, the commit a merge made it, to `previous`, the one it had right
    /// before, when nothing moved it since.
    ///
    /// Compares and replaces only, and only a merge commit made right on `previous`. Checked out in
    /// `repository`, the branch goes back when HEAD is still `merged` and the folder has no uncommitted
    /// changes, its files with it; checked out nowhere, the ref goes back only from `merged`. Checked out in
    /// another folder, it stays.
    /// - Parameters:
    ///   - branch: The branch merged into, a short name.
    ///   - merged: What the merge made it, ``MergeOutcome/merged(head:uncommitted:)``.
    ///   - previous: What it was before the merge, the first parent of `merged`.
    ///   - repository: The folder the merge ran in.
    /// - Returns: `undone`, or why the branch stays as it is.
    /// - Throws: `GitError` when git fails, the branch moving at that very moment among the causes.
    func undoMerge(into branch: String, merged: String, previous: String, in repository: URL) async throws
        -> MergeUndo

    /// Returns the merge or rebase that stopped halfway in the working copy, `nil` when none did.
    ///
    /// Only a text file both sides changed counts as resolved once its markers are gone; every other
    /// unmerged path stays conflicted until `git add` or `git rm` takes it out of the unmerged ones.
    /// - Parameters:
    ///   - repository: The working copy.
    ///   - status: Its status when just read, so it is not read twice; `nil` reads it.
    /// - Returns: The stop, `nil` when nothing stopped.
    /// - Throws: `GitError`.
    func operationInProgress(in repository: URL, status: StatusSnapshot?) async throws -> GitOperation?

    /// Returns the tracked files changed since `operation` stopped that an abort loses too, the files git
    /// stopped on left out: their resolutions are counted apart.
    ///
    /// A rebase started from a clean tree and its abort resets hard: every change from HEAD beyond the
    /// replayed commit's files counts. A merge's abort keeps unstaged edits of files it left alone: changes
    /// staged beyond the files it brought count. For both, edits of the stop's own files (the replayed
    /// commit's, the merge's) made after this client first read the stop count too.
    func changesSinceStop(_ operation: GitOperation, in repository: URL) async throws -> [String]

    /// Undoes the stopped merge or rebase: `git merge --abort` or `git rebase --abort`.
    ///
    /// Only the stop `operation` shows is undone; with none in progress any more nothing happens.
    /// - Throws: `GitError.operationChanged` when another stop took its place meanwhile, or another
    ///   `GitError`.
    func abort(_ operation: GitOperation, in repository: URL) async throws

    /// Finishes the stopped merge with its own message (`git commit --no-edit`), or replays the rest of
    /// the rebase (`git rebase --continue`).
    ///
    /// Unmerged files without conflict markers are marked resolved first; the merge commit takes the
    /// whole index, as git requires.
    /// - Returns: What is still in progress: `nil` once finished, the rebase when it stopped again.
    /// - Throws: `GitError.unresolvedConflicts` while a file is not resolved, nothing changed;
    ///   `GitError.operationChanged` when another stop took its place meanwhile; or another `GitError`.
    func continueOperation(_ operation: GitOperation, in repository: URL) async throws -> GitOperation?

    /// Leaves out the commit a stopped rebase is replaying and replays the rest (`git rebase --skip`).
    ///
    /// The commit's changes, the resolutions and every other change since the stop are dropped, as git
    /// resets to HEAD; conflicts are no reason to refuse.
    /// - Returns: What is still in progress: `nil` once finished, the rebase when it stopped again.
    /// - Throws: `GitError.operationChanged` when another stop took its place meanwhile, or when it stopped
    ///   on no commit (a merge, an `exec` or `break` line); or another `GitError`.
    func skip(_ operation: GitOperation, in repository: URL) async throws -> GitOperation?

    /// Starts merging `target` into the branch checked out in `repository` and stops before the commit
    /// (`git merge --no-ff --no-commit`), so that its conflicts can be resolved there.
    ///
    /// Uncommitted changes are not set aside: git refuses where the merge would touch them.
    /// - Returns: The merge in progress, conflicted or not; `.finished` when there was nothing to merge.
    /// - Throws: `GitError.mergeInProgress` or `GitError.rebaseInProgress` when one already stopped there;
    ///   `GitError.commandFailed` with git's text when it refused to start, as over an untracked file the
    ///   merge would overwrite; or another `GitError`.
    func startMerge(_ target: String, in repository: URL) async throws -> OperationStart

    /// Starts rebasing the branch checked out in `repository` onto `target` (`git rebase`), without setting
    /// uncommitted changes aside.
    ///
    /// - Returns: The rebase stopped at a commit; `.finished` when it replayed every commit.
    /// - Throws: `GitError.mergeInProgress` or `GitError.rebaseInProgress` when one already stopped there;
    ///   `GitError.commandFailed` with git's text when it refused to start, as over uncommitted changes; or
    ///   another `GitError`.
    func startRebase(onto target: String, in repository: URL) async throws -> OperationStart

    /// Merges `target` into the branch checked out in `repository`, or rebases that branch onto it: Merge and
    /// Rebase of a branch's menu.
    ///
    /// Uncommitted changes go into the stash only when they must, as for ``update(_:onto:in:)``, and come back once
    /// it is done. A stop on conflicts stays for the user to continue or abort, the stashed changes with it: git
    /// puts them back when it ends.
    /// - Parameters:
    ///   - mode: Merge (a merge commit, or a fast-forward when the branch has no commits of its own) or rebase.
    ///   - target: The branch to take in, such as `feature/login` or `origin/main`.
    ///   - repository: The working copy.
    /// - Returns: Done, with what became of the uncommitted changes; up to date when the branch already holds
    ///   `target`; or the stop.
    /// - Throws: `GitError.mergeInProgress` or `GitError.rebaseInProgress` when one already stopped there;
    ///   `GitError.commandFailed` with git's text when it refused, nothing changed; or another `GitError`.
    func integrate(_ mode: PullMode, _ target: String, in repository: URL) async throws -> IntegrationOutcome

    /// Applies `commit` onto the branch checked out in `repository`, as a new commit with its message and author:
    /// Cherry-pick of the Git log.
    ///
    /// Uncommitted changes stay where they are; git refuses when the pick would touch them. A stop on conflicts
    /// stays for the user to continue or abort.
    /// - Returns: The new commit; nothing to apply when the branch has the changes already; or the stop.
    /// - Throws: `GitError.mergeInProgress`, `.rebaseInProgress` or `.cherryPickInProgress` when one already
    ///   stopped there; `GitError.commandFailed` with git's text when it refused, nothing changed; or another
    ///   `GitError`.
    func cherryPick(_ commit: String, in repository: URL) async throws -> CherryPickOutcome

    /// Returns each file the stopped `operation` could not merge, with what each side did to it.
    func unmergedFiles(of operation: GitOperation, in repository: URL) async throws -> [UnmergedFile]

    /// Resolves the text files `paths` of the stopped `operation`, which git left with conflict markers, with
    /// what `side` did: each checked out from it over what the work tree holds and staged.
    ///
    /// Paths no longer unmerged are left alone. A conflict no edit resolves takes a choice of its own
    /// (``resolve(_:choosing:of:in:)``), which asks before it loses work: one among `paths` refuses them all.
    /// - Throws: `GitError.operationChanged` when another stop took its place meanwhile, or none is left;
    ///   `GitError.commandFailed` when a path is a conflict no edit resolves, nothing changed; or another
    ///   `GitError`.
    func accept(_ side: ConflictSide, paths: [String], of operation: GitOperation, in repository: URL) async throws

    /// Returns what the conflict at `path` of the stopped `operation` is, what each side holds there and what
    /// the work tree does, for the user to choose how it is resolved.
    ///
    /// - Parameters:
    ///   - path: One of ``GitOperation/terminalPaths``; either path of a file against a link reads the pair.
    ///   - operation: The stop as the caller last read it.
    ///   - repository: The work tree the stop is in.
    /// - Returns: The conflict; `nil` when `path` is no longer unmerged, or an edit of the file resolves it.
    /// - Throws: `GitError.operationChanged` when another stop took its place meanwhile, or none is left; or
    ///   another `GitError`.
    func conflictDetails(_ path: String, of operation: GitOperation, in repository: URL) async throws
        -> ConflictDetails?

    /// Resolves the conflict `details` describes with `choice`, one of its kind's
    /// (``ConflictKind/choices``), only while the stop, the conflict and the work tree are as `details` saw
    /// them.
    ///
    /// What the choice removes from the work tree goes to the Trash first, then git changes only the index:
    /// a file, a folder with every file in it, a link, a file edited since the stop that a side's version
    /// replaces. A submodule's folder moves to the chosen commit only when it is checked out, holds no
    /// changes and sits at a commit of the stop.
    /// - Parameters:
    ///   - details: The conflict as ``conflictDetails(_:of:in:)`` read it and the user was shown it.
    ///   - choice: How to resolve it.
    ///   - operation: The stop as the caller last read it.
    ///   - repository: The work tree the stop is in.
    /// - Returns: What came of it beyond the resolution.
    /// - Throws: `GitError.operationChanged` when another stop took its place meanwhile, or none is left;
    ///   `GitError.changedOnDisk` when the conflict or its files changed since `details`, nothing touched;
    ///   `GitError.holdsRepository` when Keep file would remove a folder holding a repository, nothing
    ///   touched; `GitError.trashFailed` when an item could not go to the Trash; or another `GitError`.
    @discardableResult
    func resolve(
        _ details: ConflictDetails,
        choosing choice: ConflictChoice,
        of operation: GitOperation,
        in repository: URL
    ) async throws -> ConflictChoiceOutcome

    /// Returns the bytes of the file at `path` in the work tree of `repository`, read without following a
    /// link; `nil` when no regular file is there or it cannot be read.
    func workTreeContents(_ path: String, in repository: URL) async -> Data?

    /// Resolves `path` of the stopped `operation` with `contents`: writes them over the file, as they are,
    /// and stages it, only while the file still holds `onDisk`.
    ///
    /// - Parameters:
    ///   - path: The file, relative to `repository`.
    ///   - contents: What the file becomes.
    ///   - onDisk: The file's bytes the resolution was made against, as ``workTreeContents(_:in:)`` read
    ///     them; `nil` when there was no file.
    ///   - operation: The stop as the caller last read it.
    ///   - repository: The work tree the stop is in.
    /// - Throws: `GitError.operationChanged` when another stop took its place meanwhile, or none is left;
    ///   `GitError.changedOnDisk` when the file no longer holds `onDisk`, with nothing written; or another
    ///   `GitError`, as when the path is a link.
    func resolve(
        _ path: String,
        with contents: Data,
        replacing onDisk: Data?,
        of operation: GitOperation,
        in repository: URL
    ) async throws

    // MARK: - Worktrees

    /// Returns the working copies of the repository, the main checkout first.
    func worktrees(in repository: URL) async throws -> [Worktree]

    /// Creates a worktree at `path` on a new branch `branch` started from `base`; the branch tracks `base` only when
    /// that is the remote branch of its own name, as ``createBranch(_:at:checkout:in:)`` does.
    func addWorktree(at path: URL, newBranch branch: String, base: String, in repository: URL) async throws

    /// Removes a worktree folder; `force` says which safety checks to override.
    func removeWorktree(at path: URL, force: WorktreeRemovalForce, in repository: URL) async throws

    /// Removes the worktree at `path` without force, only while its HEAD is still `head`.
    ///
    /// - Parameters:
    ///   - path: The worktree.
    ///   - head: The commit its HEAD was seen at: a commit made there since may hold work.
    ///   - repository: Any worktree of the repository.
    /// - Throws: `GitError.headMoved` when its HEAD is elsewhere or unreadable; git's error when it refuses.
    func removeWorktree(at path: URL, ifHeadIs head: String, in repository: URL) async throws

    /// Clears the lock of a worktree (`git worktree unlock`).
    func unlockWorktree(at path: URL, in repository: URL) async throws

    /// Reconnects a worktree folder that moved back to where git expects it (`git worktree repair`).
    func repairWorktree(at path: URL, in repository: URL) async throws

    /// Returns the git directory shared by all worktrees of the repository, as an absolute path.
    func commonDir(in repository: URL) async throws -> URL

    // MARK: - Files a workspace copies

    /// Returns the paths git does not track that match `patterns`, ignored ones too: `ls-files --others --ignored
    /// --directory` with each pattern an `--exclude`. A folder matched as a whole ends with `/`.
    func untrackedPaths(matching patterns: [String], in repository: URL) async throws -> [String]

    /// Returns the paths of `paths` git ignores: one `check-ignore` for all.
    func ignoredPaths(_ paths: [String], in repository: URL) async throws -> [String]

    /// Returns the files git tracks at or under `paths`, by path from the root.
    func trackedFiles(under paths: [String], in repository: URL) async throws -> [String]

    // MARK: - Ignore files

    /// Returns the rule that makes git ignore `path`, its own or a folder's above it (`check-ignore -v`); `nil` when
    /// none does, or git tracks the path.
    func ignoreRule(of path: String, in repository: URL) async throws -> IgnoreRule?

    /// Adds the line that names exactly `path` (``IgnoreLine/exact(_:isFolder:)``) at the end of `file`:
    /// `.gitignore` at the root of `repository`, or `info/exclude` of the git directory its worktrees share; a file
    /// not there yet is made, a line there already is not written again.
    ///
    /// Refused, with nothing written, while git tracks the path (a folder: every file in it, none new) or ignores
    /// it already.
    func ignore(_ path: String, isFolder: Bool, in file: IgnoreFile, repository: URL) async throws -> IgnoreOutcome

    /// Returns the id of a tree of the working copy as it is now: tracked and untracked files,
    /// ignored ones left out.
    ///
    /// Works on a copy of the index and a scratch object store, so the user's index, staging,
    /// `index.lock` and `.git/objects` are untouched.
    /// Two calls give the same id exactly when no file changed in between.
    func worktreeTree(in repository: URL) async throws -> String
    /// Returns the ones of the top-level `paths` that `revision` holds as symbolic links.
    func symbolicLinks(_ paths: [String], at revision: String, in repository: URL) async throws -> Set<String>
    /// Returns the stash entries merges into the main checkout left, newest first.
    func mergeStashes(in repository: URL) async throws -> [MergeStash]
}

extension GitClient {
    /// Reads the whole file and keeps its first `limit` bytes; a client of a machine reads no more than that.
    package func fileContents(_ path: String, at revision: Revision, in repository: URL, readingAtMost limit: Int)
        async throws -> Data?
    {
        try await fileContents(path, at: revision, in: repository).map {
            $0.count > limit ? Data($0.prefix(limit)) : $0
        }
    }

    /// Merges `branch` into the branch checked out in `repository`, its uncommitted changes put aside
    /// in the stash meanwhile when the merge meets them (``MergeStashReason``).
    package func merge(_ branch: String, strategy: MergeStrategy, in repository: URL) async throws -> MergeOutcome {
        try await merge(branch, named: branch, strategy: strategy, uncommitted: .stashed, in: repository)
    }

    /// Returns the merge or rebase that stopped halfway in the working copy, reading its status;
    /// `nil` when none did.
    package func operationInProgress(in repository: URL) async throws -> GitOperation? {
        try await operationInProgress(in: repository, status: nil)
    }

    /// Returns true when `target` holds everything of `revision`.
    ///
    /// It does when `revision` is in its history, or when merging `revision` into it would change no
    /// file, as after a squash.
    package func holds(_ target: String, _ revision: String, in repository: URL) async throws -> Bool {
        if try await commitCount("\(target)..\(revision)", in: repository) == 0 { return true }
        return try await holdsChanges(target, of: revision, in: repository)
    }

    /// Returns true when `target` has the changes of the commits missing from its history anyway: merging
    /// `revision` into it would change no file, as after a squash or a cherry-pick, or it has those commits by
    /// their content (``holdsPatches(_:of:in:)``), as after a cherry-pick whose files it changed again.
    package func holdsChanges(_ target: String, of revision: String, in repository: URL) async throws -> Bool {
        let merged = try await checkMerge(revision, into: target, in: repository)
        // A branch merged into itself writes its own tree: the tree `target` has now.
        if merged.isClean, let tree = merged.tree,
            try await checkMerge(target, into: target, in: repository).tree == tree
        {
            return true
        }
        return try await holdsPatches(target, of: revision, in: repository)
    }
}
