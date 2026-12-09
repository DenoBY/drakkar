#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What happened to one step of a removal.
package struct RemovalStepResult: Sendable, Hashable, Codable {
    /// What the step came to.
    package enum Outcome: Sendable, Hashable, Codable {
        case done
        case failed(reason: String)
        /// The teardown command's outcome; anything but success counts as a failed step.
        case teardown(SetupOutcome)
        /// The teardown is readied and waits for the purge of the trashed folder.
        case teardownAtPurge
        /// The branch stays: it has commits that are not merged.
        case keptBranch(uniqueCommits: Int)
    }

    package var step: RemovalStep
    package var outcome: Outcome
    /// For a teardown: the workspace's own `.drakkar/workspace/` it moved aside first, `nil` when it moved none.
    package var setAside: SetAsideScripts?
    /// For a teardown that was to run: its run as the workspace run log keeps it.
    package var run: WorkspaceCommandRun?

    package init(
        step: RemovalStep,
        outcome: Outcome,
        setAside: SetAsideScripts? = nil,
        run: WorkspaceCommandRun? = nil
    ) {
        self.step = step
        self.outcome = outcome
        self.setAside = setAside
        self.run = run
    }

    /// True when the step did not do what it should have.
    package var failed: Bool {
        switch outcome {
        case .done, .keptBranch, .teardownAtPurge:
            false
        case .failed:
            true
        case .teardown(let setup):
            !setup.succeeded
        }
    }
}

/// What a removal did, for the notices after Delete.
package struct RemovalResult: Sendable, Hashable, Codable {
    /// The steps that ran, in order.
    package var steps: [RemovalStepResult]
    /// The steps left out because an earlier one failed and the plan stopped there.
    package var skipped: [RemovalStep]
    /// The worktrees moved into the trash, in the order they went; the others were erased.
    package var trashed: [TrashedWorktree]

    package init(steps: [RemovalStepResult] = [], skipped: [RemovalStep] = [], trashed: [TrashedWorktree] = []) {
        self.steps = steps
        self.skipped = skipped
        self.trashed = trashed
    }

    /// True when every step ran and none failed.
    package var completed: Bool {
        skipped.isEmpty && !steps.contains(where: \.failed)
    }

    /// True when the plan stopped before its end.
    package var stopped: Bool {
        !skipped.isEmpty
    }
}

/// Where a removal moves worktree folders instead of erasing them.
package struct TrashRequest: Sendable, Hashable, Codable {
    /// The workspace root, `nil` while workspaces live in the repository.
    package var root: URL?
    /// Groups everything one Delete trashes, so one Undo brings it all back.
    package var batch: UUID
    /// The branch the removed worktrees were merged into, when their branches go with `-D` because their
    /// tips were verified merged (a squash, a merge into a parent, Drakkar's own removal of a merged
    /// child): the purge deletes a branch only while this one still holds its tip.
    package var mergedInto: String?
    /// The folder whose HEAD `git branch -d` checks the branches against at the purge: the parent of
    /// agents' copies, which may be a workspace on another branch than the main checkout's. `nil`
    /// checks in the main checkout.
    package var branchCheckFolder: URL?

    /// The deleted workspace's name in Drakkar's tools, kept with its teardown for the run log; `nil` names it
    /// by its folder.
    package var workspaceName: String?

    /// The tip each branch had when the removal was checked: its `-D` deletes the branch only at that commit, so
    /// commits made since stay. `nil` deletes at the tip found then.
    package var branchTips: [String: String]?

    package init(
        root: URL?,
        batch: UUID,
        mergedInto: String? = nil,
        branchCheckFolder: URL? = nil,
        branchTips: [String: String]? = nil
    ) {
        self.root = root
        self.batch = batch
        self.mergedInto = mergedInto
        self.branchCheckFolder = branchCheckFolder
        self.branchTips = branchTips
    }
}

/// A trashed worktree Undo could not bring back.
package struct RestoreFailure: Sendable, Hashable, Codable {
    package var record: TrashedWorktree
    package var reason: String
    /// The Undo did not reach the machine that keeps the trash: nothing was moved, and it can be tried again.
    package var notReached: Bool

    package init(record: TrashedWorktree, reason: String, notReached: Bool = false) {
        self.record = record
        self.reason = reason
        self.notReached = notReached
    }
}

/// A trashed worktree the purge left, wholly or partly.
package struct PurgeFailure: Sendable, Hashable, Codable {
    /// The record as it stays, with ``TrashedWorktree/failedTeardown`` when its teardown failed.
    package var record: TrashedWorktree
    package var reason: String

    package init(record: TrashedWorktree, reason: String) {
        self.record = record
        self.reason = reason
    }
}

/// A teardown a purge ran in a trashed worktree.
package struct PurgedTeardown: Sendable, Hashable, Codable {
    /// The record with the teardown that ran, and with ``TrashedWorktree/failedTeardown`` when it failed.
    package var record: TrashedWorktree
    package var run: WorkspaceCommandRun

    package init(record: TrashedWorktree, run: WorkspaceCommandRun) {
        self.record = record
        self.run = run
    }
}

/// What a purge did.
package struct PurgeResult: Sendable, Hashable, Codable {
    /// The worktrees it left, wholly or partly, with why.
    package var failures: [PurgeFailure]
    /// The teardowns it ran, failed ones too.
    package var teardowns: [PurgedTeardown]
    /// The worktrees whose folder it erased, as they were handed to it; git's entry or the branch of one
    /// may have stayed (``failures``).
    package var erased: [TrashedWorktree]

    package init(failures: [PurgeFailure] = [], teardowns: [PurgedTeardown] = [], erased: [TrashedWorktree] = []) {
        self.failures = failures
        self.teardowns = teardowns
        self.erased = erased
    }
}

/// What a purge does with the teardown Delete readied for a trashed worktree.
package enum TeardownAtPurge: Sendable, Hashable, Codable {
    /// Runs it first, stopping it with its whole process group once it runs longer than `limit`; when it
    /// fails or is stopped so, the worktree stays in the trash, marked with the run.
    case run(limit: Duration)
    /// Erases the worktree without running it.
    case skip
}

/// Removes the workspaces of a machine and keeps its trash, on the disk of the machine: the steps of a Delete, Undo,
/// the purge with the teardowns Delete readied, and what is left of the folder of a workspace of several repositories.
///
/// A removal and a purge run to their end whatever becomes of their caller, but for their teardowns: cancelling the
/// caller stops the one running and each one after.
package protocol WorkspaceRemover: Sendable {
    /// Runs the steps of a `WorktreeRemovalPlan`.
    ///
    /// A failed step whose `continuesOnFailure` is false stops the rest. Teardown uses the same command source and
    /// approval as setup.
    ///
    /// With `trash`, each removed folder is renamed into the trash on its volume and its git entry stays, marked; the
    /// teardown, readied with the workspace's command, scripts and variables, and the deletion of its branch wait for
    /// ``purge(_:teardown:)``. A folder that cannot be renamed, such as one on another volume, is erased as without
    /// `trash`: its teardown runs right before.
    ///
    /// - Parameters:
    ///   - steps: The plan's steps, in order.
    ///   - project: Root of the main checkout.
    ///   - preferences: The project's teardown command and approvals.
    ///   - trash: Where folders go instead of being erased, `nil` to erase them.
    ///   - projects: `$DRAKKAR_PROJECTS` of the teardown in a workspace of several repositories, as its record names
    ///     them now; `nil` for any other workspace.
    /// - Returns: What each step did, what was skipped and what went to the trash.
    func remove(
        plan steps: [RemovalStep],
        in project: URL,
        preferences: ProjectPreferences,
        trash: TrashRequest?,
        projects: [String]?
    ) async -> RemovalResult

    /// Moves trashed worktrees back to their paths, parents before the copies inside them, and reconnects them with
    /// `git worktree repair`; a worktree whose path is taken again stays in the trash.
    ///
    /// - Returns: The worktrees that did not come back, with why.
    func restore(_ trashed: [TrashedWorktree]) async -> [RestoreFailure]

    /// Erases trashed worktrees for good: the teardown Delete readied, in the trashed folder, then the folder, git's
    /// entry, then the branch as the Delete dialog chose (`-d` or `-D`), unless it got new commits since.
    ///
    /// A worktree whose path holds a worktree again is left alone. One whose teardown fails stays in the trash, its
    /// record marked with the run (``TrashedWorktree/failedTeardown``); one whose teardown was stopped stays
    /// unmarked, for the next purge.
    ///
    /// - Returns: What stayed, with why, and the teardowns that ran.
    func purge(_ trashed: [TrashedWorktree], teardown: TeardownAtPurge) async -> PurgeResult

    /// Returns the trashed worktrees under the workspace root `root` and in the given repositories' own trash.
    func trashedWorktrees(root: URL?, projects: [URL]) async -> [TrashedWorktree]

    /// Removes the links to the files of `root` the machine made in the folder of a workspace of several
    /// repositories, and nothing else.
    func unlinkRootFiles(_ root: URL, in folder: URL) async throws

    /// Returns those of `paths`, relative to `folder`, that are links to the files of `root` Drakkar made: no one's
    /// work; none when the machine cannot tell.
    func rootLinks(among paths: [String], in folder: URL, root: URL) async -> Set<String>

    /// Returns the names in the folder of a workspace of several repositories, sorted, links to the files of `root`
    /// left out; none when the folder is gone.
    func groupFolderEntries(_ folder: URL, root: URL) async throws -> [String]

    /// Returns the names of the entries of its root that the folder of a workspace whose root is no repository took
    /// as copies and still holds as they were copied; none when the machine cannot tell.
    func unchangedRootCopies(in folder: URL) async -> [String]

    /// Removes from the folder of a workspace whose root is no repository what Drakkar put there, before the folder
    /// goes: the synced files at `roots`, the root's entries it copied and the `.drakkar/workspace/` it copied, each
    /// when unchanged, then its notes.
    func removeOwnRootCopies(in folder: URL, roots: [String]) async throws

    /// Removes the folder of a workspace whose root is no repository when nothing but Finder's file is left in it.
    ///
    /// - Returns: True when the folder is gone.
    func removeGroupFolderIfEmpty(_ folder: URL) async throws -> Bool

    /// Returns the projects' copies in the folder of a subagent's copy of a workspace of several repositories: the
    /// folder itself when it is a git work tree, then each folder on its first level that is one; none when the
    /// machine cannot tell.
    func groupCopyProjects(in folder: URL) async -> [URL]

    /// Removes the folder of a subagent's copy of a workspace of several repositories whose projects' copies are
    /// gone, when nothing but links is left in it.
    ///
    /// - Returns: False when it holds anything else, which keeps it; true when it is gone.
    func removeGroupCopyFolderIfOnlyLinks(_ folder: URL) async throws -> Bool
}
