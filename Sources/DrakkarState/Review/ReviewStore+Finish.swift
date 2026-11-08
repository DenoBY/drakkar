import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// What a pull request look-up asked `gh` about: the same again needs no new look-up for a while.
nonisolated struct PullRequestLookup: Sendable, Hashable {
    /// The copy, by ``ReviewStore/key(_:)``.
    var copy: String
    /// The branch on origin.
    var branch: String
    /// The commit on origin, when it is known.
    var pushedHead: String?
    var behind: Int
}

/// Git facts of a working copy that Review shows and its dialogs need.
package nonisolated struct CopyFacts: Sendable {
    package var status: StatusSnapshot
    /// Commits of the copy's branch that the main branch does not have, newest first; empty for main.
    package var commits: [Commit]

    /// Branch checked out in the copy.
    package var branch: String? { status.branch }
    /// Uncommitted paths, untracked ones included.
    package var uncommitted: [String] { status.changes.map(\.path) }
}

extension ReviewStore {
    /// Reads the status of a copy and, for a workspace, its commits not in `base`.
    func copyFacts(of workspace: WorkspaceModel, base: String) async throws -> CopyFacts {
        guard let project else { throw CancellationError() }
        let git = project.services.git
        let status = try await git.status(in: workspace.path)
        guard !workspace.isMain, let branch = status.branch ?? workspace.branch else {
            return CopyFacts(status: status, commits: [])
        }
        let commits = try await git.log(LogQuery(scope: .revisions(["\(base)..\(branch)"])), in: project.project.root)
        return CopyFacts(status: status, commits: commits)
    }

    /// True while `workspace` is still a copy of the project: the main checkout, a workspace, an agent's
    /// copy or an external worktree.
    func isCurrent(_ workspace: WorkspaceModel) -> Bool {
        guard let project else { return false }
        return workspace.isMain || project.copies.contains { $0 === workspace }
    }

    /// True when Review offers Merge for the copy: only Drakkar's workspaces merge into the main branch.
    ///
    /// An agent's copy goes back through its agent or a cherry-pick; an external worktree belongs to
    /// the tool that made it.
    package func canMerge(_ workspace: WorkspaceModel) -> Bool {
        workspace.isWorkspace
    }

    /// True when Review offers Push and Create pull request for the copy; the same copies as Merge.
    package func canPush(_ workspace: WorkspaceModel) -> Bool {
        workspace.isWorkspace
    }

    /// How long the pull request found for a branch stands before `gh` is asked again.
    static let pullRequestEvery: Duration = .seconds(60)

    /// Looks up the pull request of a pushed branch: a workspace shows it in the header, and its target
    /// becomes the base of any copy's "vs".
    func loadPullRequest(of workspace: WorkspaceModel, facts: CopyFacts) {
        guard let upstream = facts.status.upstream, let github = services?.github else { return }
        let branch = ReviewNaming.remoteBranch(fromUpstream: upstream)
        let key = Self.key(workspace)
        let lookup = PullRequestLookup(
            copy: key,
            branch: branch,
            // Known only while nothing is waiting to be pushed: the tip on origin is then HEAD.
            pushedHead: facts.status.ahead == 0 ? facts.status.head : nil,
            behind: facts.status.behind
        )
        // Every write in the copy reads the changes again; `gh` is asked again only when the branch or
        // what is on origin changed, or a while later, and a look-up still running is not cut short.
        if let last = pullRequestLookup, last.of == lookup, ContinuousClock.now - last.started < Self.pullRequestEvery {
            return
        }
        pullRequestLookup = (lookup, .now)
        pullRequestTask?.cancel()
        pullRequestTask = Task { [weak self] in
            do {
                let found = try await github.pullRequest(
                    forBranch: branch,
                    head: lookup.behind == 0 ? lookup.pushedHead : nil,
                    in: workspace.path
                )
                guard let self, !Task.isCancelled else { return }
                if let found, !workspace.isMain { self.pullRequests[key] = ReviewPullRequest(found) }
                self.usePullRequestBase(found, of: workspace)
            } catch {
                // No gh, signed out or offline: no PR chip, and the base is found without it.
                Self.log.debug("No pull request info: \(String(describing: error), privacy: .private)")
            }
        }
    }

    // MARK: - Merge

    /// Where Merge of `workspace` goes.
    ///
    /// It is its parent workspace's branch while that workspace is there, else the branch it was made from
    /// (``ProjectStore/mergeTarget(of:)``). Menus title Merge with its ``MergeTarget/name``.
    package func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget {
        project?.mergeTarget(of: workspace)
            ?? MergeTarget(branch: mainBranch, folder: workspace.path, isParent: false)
    }

    /// The message of the merge commit the open Merge dialog makes; empty while no Merge dialog is open.
    ///
    /// It starts as ``ChildMergeMessage`` and the dialog edits it; a blank one leaves git's own.
    package var mergeMessage: String {
        get {
            guard case .merge(let facts) = dialog else { return "" }
            return facts.message
        }
        set {
            guard case .merge(var facts) = dialog else { return }
            facts.message = newValue
            dialog = .merge(facts)
        }
    }

    /// The message of the commit a squash in the open Merge dialog makes; empty while none is open.
    ///
    /// It starts titled after the session with the task at the end; a blank one gets that text back.
    package var squashMessage: String {
        get {
            guard case .merge(let facts) = dialog else { return "" }
            return facts.squashMessage
        }
        set {
            guard case .merge(var facts) = dialog else { return }
            facts.squashMessage = newValue
            dialog = .merge(facts)
        }
    }

    /// The squash commit's message before any edit.
    func defaultSquashMessage(of workspace: WorkspaceModel, commits: [Commit], branch: String, task: String?)
        -> String
    {
        let title = project?.tab(for: workspace)?.agentPane?.sessionTitle
        let message = ReviewNaming.squashMessage(title: title, commits: commits, branch: branch)
        return ChildMergeMessage.appendingTask(task, to: message)
    }

    /// Opens the Merge dialog for a workspace.
    package func beginMerge(_ workspace: WorkspaceModel) async {
        guard canMerge(workspace) else { return }
        if isGroup(workspace) {
            await beginGroupMerge(workspace)
            return
        }
        do {
            guard let facts = try await mergeFacts(of: workspace) else {
                notice = .failure(title: "Nothing to merge", detail: "\(workspace.name) has no branch checked out.")
                return
            }
            // Re-check after await: the workspace may have been deleted meanwhile.
            guard isCurrent(workspace) else { return }
            show(.merge(facts))
        } catch {
            notice = .failure(title: "Merge not started", detail: ProjectStore.message(of: error))
        }
    }

    /// Reads what a Merge of `workspace` goes by: the Merge dialog shows it, `merge_workspace` merges by it.
    ///
    /// - Returns: The facts with the default messages; `nil` when the workspace has no branch checked out.
    /// - Throws: Git's error.
    func mergeFacts(of workspace: WorkspaceModel) async throws -> MergeFacts? {
        guard let project else { throw CancellationError() }
        // The dialog counts unsent notes, the ones kept from the last launch too.
        await notesReady()
        // A base checked out nowhere is merged into only once read as a local branch.
        await project.readLocalBranches()
        let into = project.mergeTarget(of: workspace)
        let base = into.branch
        let facts = try await copyFacts(of: workspace, base: base)
        // Merge takes the branch's commits; what is uncommitted stays in the workspace.
        let stats = try await project.services.git.numstat(
            .committedSinceMergeBase(base: base),
            paths: [],
            in: workspace.path
        )
        guard let branch = facts.branch ?? workspace.branch else { return nil }
        let uncommittedInTarget = try await uncommittedCount(in: into)
        let linkRefusal = try await agentLinkRefusal(merging: branch, into: base, in: workspace.path)
        let message = ChildMergeMessage(branch: branch, target: base, commits: facts.commits)
        let task = project.workspaceMarker(of: workspace)?.task
        return MergeFacts(
            workspace: workspace,
            branch: branch,
            target: base,
            into: into,
            commits: facts.commits,
            fileCount: stats.count,
            additions: stats.reduce(0) { $0 + ($1.additions ?? 0) },
            deletions: stats.reduce(0) { $0 + ($1.deletions ?? 0) },
            uncommittedInTarget: uncommittedInTarget,
            refusal: linkRefusal ?? refusal(into: into, uncommitted: uncommittedInTarget),
            message: message.text,
            squashMessage: defaultSquashMessage(of: workspace, commits: facts.commits, branch: branch, task: task),
            task: task,
            unsentNotes: notes(of: workspace).count,
            uncommittedInWorkspace: facts.uncommitted,
            tip: facts.status.head
        )
    }

    /// Uncommitted files of the folder a merge goes into, the worktrees nested in it left out; none for a
    /// merge without a folder.
    func uncommittedCount(in target: MergeTarget) async throws -> Int {
        guard let project else { throw CancellationError() }
        guard target.checkout == .inFolder else { return 0 }
        guard target.isParent else { return project.uncommittedCount }
        let nested = project.inventory.map { project.nested(in: $0, of: target.folder) } ?? []
        return try await project.services.git.status(in: target.folder).excluding(nested: nested).changes.count
    }

    /// Refuses a merge of `revision` that adds a symbolic link at a synced root `target` does not have:
    /// a preset or a synced line of the project.
    ///
    /// The target keeps its synced files out of git, and git replaces ignored files without asking: the
    /// link an agent's copy got for them, once committed, would take their place and they would be lost.
    func agentLinkRefusal(
        merging revision: String,
        into target: String,
        in folder: URL,
        of store: ProjectStore? = nil
    ) async throws -> MergeRefusal? {
        guard let project = store ?? project else { throw CancellationError() }
        let git = project.services.git
        var roots = project.services.agents.presets.map(\.path)
        roots += project.workspaceSettings().sync.filter { !roots.contains($0) }
        let added = try await git.symbolicLinks(roots, at: revision, in: folder)
        guard !added.isEmpty else { return nil }
        let kept = try await git.symbolicLinks(roots, at: target, in: folder)
        return roots.first { added.contains($0) && !kept.contains($0) }.map {
            .addsAgentFileLink(path: $0, target: target)
        }
    }

    /// Returns why the merge into `target` does not run, `nil` when it does.
    ///
    /// A base checked out in another folder refuses it. A parent workspace refuses it while a merge or
    /// rebase stopped halfway in it, as its last count read it, and while it holds uncommitted changes: its
    /// agent may be writing there, so they are not put aside as the main checkout's are.
    func refusal(into target: MergeTarget, uncommitted: Int) -> MergeRefusal? {
        if case .elsewhere(let place) = target.checkout {
            return .checkedOutElsewhere(branch: target.branch, place: place)
        }
        guard target.isParent else { return nil }
        if let parent = project?.workspace(at: target.folder), let stopped = parent.stoppedOperation {
            return .parentStopped(parent: parent.name, isMerge: stopped.isMerge)
        }
        return uncommitted > 0 ? .parentHasUncommittedChanges : nil
    }

    /// Merges the workspace of the open Merge dialog into its target: the parent workspace's branch, in
    /// the parent's folder, or the branch it was made from, in the main checkout or without a folder.
    ///
    /// Git checks for conflicts first; on a conflict nothing changes and the conflict dialog opens.
    /// A parent with uncommitted changes refuses the merge, read again right before it.
    /// The workspace is deleted afterwards only when nothing changed in it since the dialog opened.
    ///
    /// - Parameters:
    ///   - way: Merge commit, squash or rebase.
    ///   - deleteAfter: Deletes the workspace and its branch after a clean merge; its agents keep their last
    ///     screens.
    package func runMerge(_ way: MergeWay, deleteAfter: Bool) async {
        guard case .merge(let facts) = dialog, let project, !isRunning, canMerge(facts.workspace) else { return }
        let generation = dialogGeneration
        let workspace = facts.workspace
        // The target may have switched branches or gone, or the workspace, since the dialog opened.
        guard project.mergeTarget(of: workspace) == facts.into, isCurrent(workspace) else {
            closeDialog()
            notice = .failure(
                title: "Nothing merged",
                detail: "\(facts.target) or \(workspace.name) changed since the dialog opened. Open it again."
            )
            return
        }
        let key = PathKey.normalized(workspace.path)
        guard project.finishingByUser.insert(key).inserted else {
            closeDialog()
            notice = Self.busyNotice(workspace, "not merged")
            return
        }
        isRunning = true
        defer {
            isRunning = false
            project.finishingByUser.remove(key)
        }
        await merge(facts, way: way, deleteAfter: deleteAfter, asker: .dialog(generation: generation))
    }

    /// True while whoever asked for the merge still waits for it: the dialog shown as its generation is
    /// still open; an agent always does.
    private func isStillAsked(_ asker: MergeAsker) -> Bool {
        guard case .dialog(let generation) = asker else { return true }
        return dialogGeneration == generation
    }

    /// Closes the Merge dialog of a merge it asked for while that dialog is still the one shown.
    private func dismiss(_ asker: MergeAsker) {
        if case .dialog(let generation) = asker { closeDialog(ifStill: generation) }
    }

    /// Runs a merge once its checks passed and the workspace is claimed for it: the Merge dialog's, or
    /// one an agent asked for, which shows its outcome in notices only, never in a dialog.
    ///
    /// - Parameters:
    ///   - facts: What the merge goes by.
    ///   - way: Merge commit, squash or rebase.
    ///   - deleteAfter: Deletes the workspace after a clean merge.
    ///   - asker: Who waits for it.
    ///   - synced: The synced files' choices of Conflicts, written once every check passed, right before git.
    /// - Returns: How it ended; the notices tell the user the same.
    @discardableResult
    func merge(
        _ facts: MergeFacts,
        way: MergeWay,
        deleteAfter: Bool,
        asker: MergeAsker,
        synced: SyncedChoices? = nil
    ) async -> MergeEnd {
        guard let project else { return .stopped(nil) }
        if let stopped = await checkBeforeMerge(
            facts,
            way: way,
            deleteAfter: deleteAfter,
            asker: asker,
            pending: synced?.paths ?? []
        ) {
            return stopped
        }
        if let synced {
            guard await synced.write() else { return .stopped(nil) }
            // Re-check after await: the dialog may have been closed or the workspace deleted meanwhile.
            guard isStillAsked(asker), isCurrent(facts.workspace) else { return .stopped(nil) }
        }
        let outcome: MergeOutcome
        do {
            outcome = try await runGit(facts, way: way, caller: asker.caller)
        } catch {
            dismiss(asker)
            let detail = ProjectStore.message(of: error)
            notice = .failure(title: "Merge failed", detail: detail)
            await project.refreshGit()
            return .stopped(detail)
        }
        switch outcome {
        case .conflicted(let paths, let withUncommitted):
            let files = await conflictFiles(
                paths,
                branch: facts.branch,
                into: facts.into.revision,
                counted: !withUncommitted,
                in: facts.into.folder
            )
            // Re-check after await: the merge dialog may have been closed meanwhile.
            guard isStillAsked(asker) else { return .stopped(nil) }
            let conflict = Self.conflict(
                facts,
                files: files,
                withUncommittedChanges: withUncommitted,
                way: way,
                deleteAfter: deleteAfter
            )
            if case .dialog = asker { show(.conflict(conflict)) }
            return .conflicted(conflict)
        case .merged(_, let uncommitted):
            dismiss(asker)
            return .merged(
                await finishMerged(facts, way: way, deleteAfter: deleteAfter, uncommitted: uncommitted, asker: asker)
            )
        }
    }

    /// Asks git to merge as `facts` and `way` say: in the target's folder, or without one when it is checked
    /// out nowhere, from the commit it is on right now.
    ///
    /// The main checkout's uncommitted changes go into the stash only when the merge needs it, and never while
    /// an agent other than `caller` works there.
    private func runGit(_ facts: MergeFacts, way: MergeWay, caller: String?) async throws -> MergeOutcome {
        guard let project else { throw CancellationError() }
        let git = project.services.git
        let revision = mergedRevision(way, facts: facts)
        let strategy = strategy(way, facts: facts)
        let into = facts.into
        guard into.checkout == .nowhere else {
            // A working agent passed the last check only because the merge meets none of its files: should it
            // write one since, git refuses rather than the stash take it.
            let leftInPlace = into.isParent || hasWorkingAgent(in: project.main, besides: caller)
            return try await git.merge(
                revision,
                named: facts.branch,
                strategy: strategy,
                uncommitted: leftInPlace ? .leftInPlace : .stashed,
                in: into.folder
            )
        }
        guard let tip = try await git.revision(into.revision, in: into.folder) else {
            throw GitError.commandFailed(command: "rev-parse", status: 1, message: "\(into.branch) is gone")
        }
        return try await git.mergeWithoutCheckout(
            revision,
            into: into.branch,
            at: tip,
            strategy: strategy,
            in: into.folder
        )
    }

    /// What "Can't merge cleanly" shows for a merge of `facts` that stops on `files`, with what Resolve myself
    /// goes on with: the way, Delete workspace after merge and the messages the Merge dialog left.
    private static func conflict(
        _ facts: MergeFacts,
        files: [ConflictFile],
        withUncommittedChanges: Bool,
        way: MergeWay,
        deleteAfter: Bool
    ) -> ConflictFacts {
        var conflict = ConflictFacts(
            workspace: facts.workspace,
            branch: facts.branch,
            target: facts.target,
            files: files,
            withUncommittedChanges: withUncommittedChanges,
            folder: facts.into.folder
        )
        conflict.way = way
        conflict.deleteAfter = deleteAfter
        conflict.message = facts.message
        conflict.squashMessage = facts.squashMessage
        return conflict
    }

    /// Reads again right before git what a merge goes by; returns how it stopped when anything refuses it.
    ///
    /// The synced files at `pending` count as resolved: their choices are written once this passes.
    private func checkBeforeMerge(
        _ facts: MergeFacts,
        way: MergeWay,
        deleteAfter: Bool,
        asker: MergeAsker,
        pending: Set<String>
    ) async -> MergeEnd? {
        // The dialog offers neither; an agent's merge refuses them on its own.
        let refusal = facts.into.checkout == .inFolder ? nil : refusal(into: facts.into, uncommitted: 0)?.reason
        if let reason = refusal ?? (way == .rebase ? facts.into.rebaseRefusal : nil) {
            dismiss(asker)
            notice = .failure(title: "Nothing merged", detail: reason)
            return .stopped(reason)
        }
        if let stopped = await isAsShown(facts, asker: asker) { return stopped }
        if facts.into.isParent, let stopped = await parentIsClean(facts, asker: asker) { return stopped }
        if let stopped = await addsNoAgentLink(facts, way: way, asker: asker) { return stopped }
        if facts.workspace.syncsAgentFiles,
            let stopped = await agentFilesMergeCleanly(
                facts,
                way: way,
                deleteAfter: deleteAfter,
                asker: asker,
                pending: pending
            )
        {
            return stopped
        }
        // Last before git: an agent that started working meanwhile would see its branch rewritten.
        if way == .rebase, let stopped = await workspaceRebasesSafely(facts, asker: asker) { return stopped }
        if facts.into.isMainCheckout, let stopped = await mainAgentKeepsItsFiles(facts, way: way, asker: asker) {
            return stopped
        }
        return nil
    }

    /// Checks the workspace's agent files before anything is merged: ones both it and the target changed
    /// in the same lines stop the merge as code conflicts do, listed with them in "Can't merge cleanly".
    ///
    /// The files at `pending` are left out: a choice for each is written before git merges.
    /// - Returns: `nil` when they join cleanly; the conflict, shown in the dialog the dialog's merge
    ///   asked for, or a stop when the dialog was closed or the workspace deleted meanwhile.
    private func agentFilesMergeCleanly(
        _ facts: MergeFacts,
        way: MergeWay,
        deleteAfter: Bool,
        asker: MergeAsker,
        pending: Set<String>
    ) async -> MergeEnd? {
        guard let project else { return .stopped(nil) }
        let agentFiles = await project.agentFileMergeConflicts(of: facts.workspace).filter {
            !pending.contains($0.path)
        }
        // Re-check after await: the dialog may have been closed or the workspace deleted meanwhile.
        guard isStillAsked(asker), isCurrent(facts.workspace) else { return .stopped(nil) }
        guard !agentFiles.isEmpty else { return nil }
        var code: [ConflictFile] = []
        let git = project.services.git
        if let check = try? await git.checkMerge(facts.branch, into: facts.into.revision, in: facts.into.folder),
            !check.isClean
        {
            code = await conflictFiles(
                check.conflictedPaths,
                branch: facts.branch,
                into: facts.into.revision,
                counted: true,
                in: facts.into.folder
            )
        }
        guard isStillAsked(asker) else { return .stopped(nil) }
        let conflict = Self.conflict(
            facts,
            files: code + agentFiles,
            withUncommittedChanges: false,
            way: way,
            deleteAfter: deleteAfter
        )
        if case .dialog = asker { show(.conflict(conflict)) }
        return .conflicted(conflict)
    }

    /// Marks the workspace merged, deletes it when asked and tells how it went.
    private func finishMerged(
        _ facts: MergeFacts,
        way: MergeWay,
        deleteAfter: Bool,
        uncommitted: UncommittedRestore,
        asker: MergeAsker
    ) async -> MergedWorkspace {
        guard let project else { return MergedWorkspace() }
        // A rebase gives the branch new commits; the other ways merged the tip the dialog showed.
        await markMerged(facts.workspace, tip: way == .rebase ? nil : facts.tip, into: facts.into)
        // Told even when reading the merge commit failed: the merge went through.
        project.noteMergedInBacklog(facts.workspace, commit: facts.workspace.mergeCommit)
        var merged = MergedWorkspace()
        if facts.workspace.syncsAgentFiles { merged.agentFiles = await carryAgentFiles(of: facts.workspace) }
        if case .keptInStash(let commit) = uncommitted { merged.stash = commit }
        // The Delete's notice becomes the merged one: only the last take is shown.
        await holdingNotices {
            if deleteAfter {
                // From here on a notice is the Delete's: one shown before must not pass for it.
                notice = nil
                switch await deleteAfterMerge(way, facts: facts, asker: asker) {
                case .deleted: merged.deleted = true
                case .kept(let reason): merged.kept = reason
                }
            }
            if !deleteAfter || merged.deleted || notice == nil {
                // A workspace gone meanwhile leaves no notice of a Delete: the merge itself is told.
                tellMerged(
                    facts,
                    deleted: merged.deleted,
                    stash: merged.stash,
                    agentFiles: merged.agentFiles,
                    deletesAfterTurn: Self.deletesAfterTurn(facts, asker: asker)
                )
            } else if let stash = merged.stash {
                addToKeptNotice(Self.stashSentence(stash))
            }
        }
        await project.refreshGit()
        if target != nil { reload() }
        return merged
    }

    /// True when an agent merged its own workspace with delete, which goes once its turn ends, unless an
    /// agent file the merge did not carry keeps it.
    private static func deletesAfterTurn(_ facts: MergeFacts, asker: MergeAsker) -> Bool {
        guard case .agent(_, true) = asker else { return false }
        // The same files the agent's answer counts as not carried.
        return !facts.workspace.agentFileConflicts.contains { $0.direction == .toBase }
    }

    /// Adds `sentence` to the notice of a Delete that did not go through: it keeps saying why, with the
    /// stash the merge left.
    private func addToKeptNotice(_ sentence: String) {
        switch notice {
        case .failure(let title, let detail)?:
            notice = .failure(title: title, detail: detail + sentence)
        case .keptAgentFiles(let title, let detail, let workspace, let file)?:
            notice = .keptAgentFiles(title: title, detail: detail + sentence, workspace: workspace, file: file)
        default:
            break
        }
    }

    /// Says the merge went through, unless the Delete after it has something to tell (a failed teardown,
    /// a branch that stays): its notice stays, with the stash the merge left the changes in.
    private func tellMerged(
        _ facts: MergeFacts,
        deleted: Bool,
        stash: String?,
        agentFiles: Int,
        deletesAfterTurn: Bool = false
    ) {
        if deleted, case .deleted(let title, let detail, let teardownFailed, let output, let undo)? = notice,
            teardownFailed || !detail.isEmpty
        {
            let kept = stash.map(Self.stashSentence) ?? ""
            notice = .deleted(
                title: title,
                detail: detail + kept,
                teardownFailed: teardownFailed,
                output: output,
                undo: undo
            )
            return
        }
        // The folders went to the trash as with Delete: its Undo moves over to the merged notice.
        var undo: DeleteUndo?
        if deleted, case .deleted(_, _, _, _, let trashed)? = notice { undo = trashed }
        notice = .merged(
            name: facts.workspace.name,
            target: facts.into.name,
            commits: facts.commits.count,
            files: facts.fileCount,
            workspaceDeleted: deleted,
            stash: stash,
            undo: undo,
            agentFiles: agentFiles,
            deletesAfterTurn: deletesAfterTurn
        )
    }

    /// Carries the merged workspace's agent files into the target now, so the merged notice can count
    /// them; a carry that left conflicts keeps its own notice, which names them.
    ///
    /// - Returns: The files carried, 0 when none were or the carry has a notice of its own.
    private func carryAgentFiles(of workspace: WorkspaceModel) async -> Int {
        guard let project else { return 0 }
        return await project.holdingNotices {
            await project.syncAgentFiles(of: workspace)
            guard let shown = project.agentFilesCarry, shown.copy == workspace.path,
                shown.carry.direction == .toBase, shown.carry.conflicts.isEmpty
            else { return 0 }
            project.takeAgentFilesCarry()
            return shown.carry.carried.count
        }
    }

    /// ` Your changes stay in stash abcdef1.`, added to a Delete notice after a merge that kept them there.
    private static func stashSentence(_ stash: String) -> String {
        " Your changes stay in stash \(stash.prefix(7))."
    }

    /// Reads the workspace and the main checkout again right before the merge.
    ///
    /// The agent may have committed since the dialog opened, and the main checkout may be on another
    /// branch now: git merges into whatever the folder has checked out. Returns a stop, with the dialog
    /// closed and a notice, when either changed. A merge into a parent workspace reads the parent in
    /// ``parentIsClean(_:asker:)``.
    private func isAsShown(_ facts: MergeFacts, asker: MergeAsker) async -> MergeEnd? {
        guard let project else { return .stopped(nil) }
        let git = project.services.git
        let workspace: StatusSnapshot
        let targetBranch: String?
        do {
            workspace = try await git.status(in: facts.workspace.path)
            // A branch checked out nowhere has no folder to switch: the merge itself moves it only from its tip.
            targetBranch =
                facts.into.isMainCheckout ? try await git.status(in: facts.into.folder).branch : facts.into.branch
        } catch {
            let detail = ProjectStore.message(of: error)
            notice = .failure(title: "Nothing merged", detail: detail)
            return .stopped(detail)
        }
        // Re-check after await: the dialog may have been closed or the workspace deleted meanwhile.
        guard isStillAsked(asker), isCurrent(facts.workspace) else { return .stopped(nil) }
        let tipMoved = facts.tip.map { $0 != workspace.head } ?? false
        guard tipMoved || workspace.branch != facts.branch || targetBranch != facts.into.branch else { return nil }
        dismiss(asker)
        let detail = Self.changedMeanwhile("\(facts.target) or \(facts.workspace.name)", asker: asker)
        notice = .failure(title: "Nothing merged", detail: detail)
        return .stopped(detail)
    }

    /// Returns the sentence of a merge stopped because `subject` changed since its facts were read.
    ///
    /// The dialog's: `main or ws-3 changed since the dialog opened. Open it again.`; an agent's merge,
    /// which read them a moment before: `… changed while the merge started. Try again.`
    private static func changedMeanwhile(_ subject: String, asker: MergeAsker) -> String {
        guard case .dialog = asker else { return "\(subject) changed while the merge started. Try again." }
        return "\(subject) changed since the dialog opened. Open it again."
    }

    /// What git merges: the tip the dialog listed the commits of.
    ///
    /// A commit the agent makes meanwhile stays out. A rebase replays the branch where it is checked out,
    /// and a blank merge message is git's own, which names the branch only when it is merged by name.
    private func mergedRevision(_ way: MergeWay, facts: MergeFacts) -> String {
        guard let tip = facts.tip else { return facts.branch }
        switch strategy(way, facts: facts) {
        case .rebase, .mergeCommit(message: nil): return facts.branch
        case .mergeCommit, .squash: return tip
        }
    }

    /// Reads the parent workspace again right before the merge into it.
    ///
    /// Its agent may have written files or switched branches since the dialog opened: git merges into
    /// whatever the folder has checked out. Returns a stop, with the refusal in the dialog and a notice,
    /// when it holds changes, and closes the dialog when it is on another branch now.
    private func parentIsClean(_ facts: MergeFacts, asker: MergeAsker) async -> MergeEnd? {
        guard let project else { return .stopped(nil) }
        let status: StatusSnapshot
        do {
            status = try await project.services.git.status(in: facts.into.folder)
        } catch {
            let detail = ProjectStore.message(of: error)
            notice = .failure(title: "Nothing merged", detail: detail)
            return .stopped(detail)
        }
        // Re-check after await: the dialog may have been closed or the workspace deleted meanwhile.
        guard isStillAsked(asker), isCurrent(facts.workspace) else { return .stopped(nil) }
        guard status.branch == facts.into.branch, project.mergeTarget(of: facts.workspace) == facts.into else {
            dismiss(asker)
            let detail = Self.changedMeanwhile(facts.target, asker: asker)
            notice = .failure(title: "Nothing merged", detail: detail)
            return .stopped(detail)
        }
        let nested = project.inventory.map { project.nested(in: $0, of: facts.into.folder) } ?? []
        let uncommitted = status.excluding(nested: nested).changes.count
        guard let refusal = refusal(into: facts.into, uncommitted: uncommitted) else { return nil }
        if case .dialog = asker {
            var refused = facts
            refused.uncommittedInTarget = uncommitted
            refused.refusal = refusal
            dialog = .merge(refused)
        }
        notice = .failure(title: "Nothing merged", detail: refusal.reason)
        return .stopped(refusal.reason)
    }

    /// Asks git right before a merge into the main checkout whether it would put that folder's uncommitted
    /// changes into the stash while an agent other than the asker works there; returns a stop, with the refusal in
    /// the dialog and a notice, when it would.
    ///
    /// The stashed files are gone from the folder until the merge ends, and what the agent writes over them
    /// meanwhile keeps them in the stash. A merge that meets none of them leaves them in place under the agent.
    private func mainAgentKeepsItsFiles(_ facts: MergeFacts, way: MergeWay, asker: MergeAsker) async -> MergeEnd? {
        guard let project, hasWorkingAgent(in: project.main, besides: asker.caller) else { return nil }
        let stash: MergeStashReason?
        do {
            stash = try await project.services.git.mergeStashReason(
                mergedRevision(way, facts: facts),
                in: facts.into.folder
            )
        } catch {
            let detail = ProjectStore.message(of: error)
            notice = .failure(title: "Nothing merged", detail: detail)
            return .stopped(detail)
        }
        // Re-check after await: the dialog may have been closed, the workspace deleted or the agent stopped.
        guard isStillAsked(asker), isCurrent(facts.workspace) else { return .stopped(nil) }
        guard let stash, hasWorkingAgent(in: project.main, besides: asker.caller) else { return nil }
        let name: String
        if case .dialog = asker { name = facts.target } else { name = project.toolName(of: project.main) }
        let refusal = MergeRefusal.targetAgentWorking(name: name, stash: stash)
        if case .dialog = asker {
            var refused = facts
            refused.refusal = refusal
            dialog = .merge(refused)
        }
        notice = .failure(title: "Nothing merged", detail: refusal.reason)
        return .stopped(refusal.reason)
    }

    /// Reads the workspace again right before a rebase, which replays its branch in its own folder.
    ///
    /// Returns a stop with a notice while its agent works, as undoing a rebase that stopped would reset
    /// what the agent wrote meanwhile, or while it holds uncommitted changes, which git refuses to rebase
    /// over. The dialog stays as it was: a merge commit or a squash may still go.
    private func workspaceRebasesSafely(_ facts: MergeFacts, asker: MergeAsker) async -> MergeEnd? {
        guard let project else { return .stopped(nil) }
        let workspace = facts.workspace
        var refusal: String?
        if hasWorkingAgent(in: workspace, besides: asker.caller) {
            refusal = "Its agent is working — a rebase rewrites the branch under it. Try again when it stops."
        } else {
            let status: StatusSnapshot
            do {
                status = try await project.services.git.status(in: workspace.path)
            } catch {
                let detail = ProjectStore.message(of: error)
                notice = .failure(title: "Nothing merged", detail: detail)
                return .stopped(detail)
            }
            // Re-check after await: the dialog may have been closed or the workspace deleted meanwhile.
            guard isStillAsked(asker), isCurrent(workspace) else { return .stopped(nil) }
            let nested = project.inventory.map { project.nested(in: $0, of: workspace.path) } ?? []
            // Untracked files stay where they are: git stops the rebase rather than overwrite one.
            if status.excluding(nested: nested).changes.contains(where: { $0.kind != .untracked }) {
                refusal = "Workspace has uncommitted changes — commit them first to rebase."
            }
        }
        guard let refusal else { return nil }
        notice = .failure(title: "Nothing merged", detail: refusal)
        return .stopped(refusal)
    }

    /// Reads again right before the merge whether what it merges adds a link at an agent root; returns a
    /// stop, with the refusal in the dialog and a notice, when it does.
    private func addsNoAgentLink(_ facts: MergeFacts, way: MergeWay, asker: MergeAsker) async -> MergeEnd? {
        let refusal: MergeRefusal?
        do {
            refusal = try await agentLinkRefusal(
                merging: mergedRevision(way, facts: facts),
                into: facts.target,
                in: facts.workspace.path
            )
        } catch {
            let detail = ProjectStore.message(of: error)
            notice = .failure(title: "Nothing merged", detail: detail)
            return .stopped(detail)
        }
        // Re-check after await: the dialog may have been closed meanwhile.
        guard isStillAsked(asker) else { return .stopped(nil) }
        guard let refusal else { return nil }
        if case .dialog = asker {
            var refused = facts
            refused.refusal = refusal
            dialog = .merge(refused)
        }
        notice = .failure(title: "Nothing merged", detail: refusal.reason)
        return .stopped(refusal.reason)
    }

    private func strategy(_ way: MergeWay, facts: MergeFacts) -> MergeStrategy {
        switch way {
        case .mergeCommit:
            let isBlank = facts.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return .mergeCommit(message: isBlank ? nil : facts.message)
        case .squash:
            let edited = facts.squashMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            return .squash(
                message: edited.isEmpty
                    ? defaultSquashMessage(
                        of: facts.workspace,
                        commits: facts.commits,
                        branch: facts.branch,
                        task: facts.task
                    )
                    : facts.squashMessage
            )
        case .rebase:
            return .rebase(branchWorktree: facts.workspace.path)
        }
    }

    /// Deletes a merged workspace unless it changed during the merge; true when it is gone.
    ///
    /// After a merge commit or a rebase into main the branch is in main, so it goes with `branch -d`. A
    /// squash leaves the branch unmerged in git's eyes: it goes with `branch -D`, and only at the tip that
    /// was squashed. A branch merged into a parent workspace, or into a base the main checkout is not on, is
    /// in that branch, not in main, which `branch -d` checks in the main checkout: it goes like a squashed
    /// one, only at the tip found in that branch. The branch follows Settings › Delete its branch when it
    /// is merged. Agents' copies inside the workspace that hold work or are busy keep it: that needs the
    /// Delete dialog. An agent's
    /// merge has no dialog where the user agreed to lose anything: ``agentKeeps(_:caller:)`` keeps
    /// the workspace for what the dialog would have listed.
    ///
    /// - Parameters:
    ///   - way: How the branch went into its target.
    ///   - facts: The merge's facts.
    ///   - asker: Who asked for the Delete.
    ///   - merged: False for an agent's Delete by itself (`delete_workspace`) at the end of its turn: its
    ///     notices and its agents' strips name no merge.
    /// - Returns: Whether the workspace went.
    func deleteAfterMerge(_ way: MergeWay, facts: MergeFacts, asker: MergeAsker, merged: Bool = true) async
        -> DeleteAfterMerge
    {
        let workspace = facts.workspace
        let keep = { (reason: String) in self.keep(workspace, reason, merged: merged) }
        if let reason = await keepsBeforeDelete(workspace, asker: asker) { return keep(reason) }
        let (changed, mergedTip) = await changeAfterMerge(way, facts: facts)
        if let changed { return keep(changed) }
        let removal: DeleteFacts
        do {
            removal = try await deleteFacts(of: workspace, mergedTip: mergedTip)
        } catch {
            return keep(Self.removalMessage(error))
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return .kept(nil) }
        // The agent may have written files since the check above: only what the Merge dialog listed is
        // agreed to be lost. Nested copies' folders it listed are not the workspace's own files here.
        let unseen = Set(removal.removed.uncommitted).subtracting(facts.uncommittedInWorkspace)
        if !unseen.isEmpty {
            return keep("New uncommitted files: " + unseen.sorted().joined(separator: ", "))
        }
        if let kept = keepForAgentFiles(removal, merged: merged) { return kept }
        let choice = removal.confirmingOwnWork(removal.defaultChoice)
        let plan = removal.snapshot.plan(choice)
        guard case .success(.steps(let steps)) = plan else {
            return keep(RemovalSnapshot.refusal(of: plan, choice: choice))
        }
        // Its notice is read as the reason it stopped: an older one must not pass for it.
        notice = nil
        if await executeRemoval(
            steps,
            of: workspace,
            snapshot: removal.snapshot,
            choice: choice,
            mergedInto: merged ? facts.into : nil,
            askedBy: asker.caller
        ) {
            return .deleted
        }
        // The removal stopped and its notice says why.
        guard case .failure(_, let detail)? = notice else { return .kept(nil) }
        return .kept(detail)
    }

    /// Reads the merged workspace again: what changed in it since the merge read it, and the tip its
    /// branch may be deleted at.
    ///
    /// - Returns: One sentence on what changed, `nil` when nothing did; the tip known to be merged.
    private func changeAfterMerge(_ way: MergeWay, facts: MergeFacts) async -> (String?, mergedTip: String?) {
        var mergedTip = way == .squash ? facts.tip : nil
        do {
            let now = try await copyFacts(of: facts.workspace, base: facts.target)
            let changed = Self.changeSince(
                tip: way == .squash ? facts.tip : nil,
                uncommitted: facts.uncommittedInWorkspace,
                now: now,
                // After a merge commit or a rebase every commit of the branch is in the target; a squash
                // copies them into one new commit, so the branch's own commits stay outside it.
                unmerged: way == .squash ? facts.commits.count : 0,
                target: facts.target
            )
            // Every commit up to this tip is in the parent's branch or the base: nothing is lost with the branch
            // there, though `branch -d` checks the main checkout's.
            if !facts.into.isMainCheckout, way != .squash { mergedTip = now.status.head }
            return (changed, mergedTip)
        } catch {
            return (ProjectStore.message(of: error), mergedTip)
        }
    }

    /// Keeps the workspace when its removal would take agent files not carried: edits a carry left behind,
    /// or files it could not read, would go with the folder unasked.
    ///
    /// - Parameters:
    ///   - removal: What the Delete read.
    ///   - merged: False for a Delete by itself, not after a merge.
    /// - Returns: The kept result with its notice, which has Open in Review; `nil` when none would go.
    func keepForAgentFiles(_ removal: DeleteFacts, merged: Bool = true) -> DeleteAfterMerge? {
        // Only its own repository's worktrees go.
        let own = removal.ownLostAgentFiles
        guard !own.isEmpty else { return nil }
        let workspace = removal.workspace
        let lost = own.map { lost in
            lost.summary + (lost.paths.isEmpty ? "" : ": " + lost.paths.joined(separator: ", ")) + "."
        }
        // Its own edits first; else those of the first copy inside that holds some.
        let shown = own.first(where: \.isTarget) ?? own.first
        let detail = lost.joined(separator: " ")
        // Its own notice, with Open in Review: `keep` would replace it with a plain failure.
        notice = .keptAgentFiles(
            title: Self.keptTitle(workspace.name, merged: merged),
            detail: detail,
            workspace: shown?.worktree ?? workspace.path,
            file: shown?.paths.first
        )
        return .kept(detail)
    }

    /// Keeps a merged workspace a Delete after the merge would remove, with the notice "Merged; ws kept", or
    /// one an agent asked to delete alone (`merged` false), with "ws not deleted".
    @discardableResult
    func keep(_ workspace: WorkspaceModel, _ reason: String, merged: Bool) -> DeleteAfterMerge {
        notice = .failure(title: Self.keptTitle(workspace.name, merged: merged), detail: reason)
        return .kept(reason)
    }

    /// Carries the merged workspace's agent files to the target before its folder goes, and returns why
    /// it stays: a conflict among them, or for an agent's merge ``agentKeeps(_:caller:)``.
    func keepsBeforeDelete(_ workspace: WorkspaceModel, asker: MergeAsker) async -> String? {
        if let conflicts = await project?.syncAgentFiles(of: workspace), !conflicts.isEmpty {
            let files = conflicts.map(\.path).joined(separator: ", ")
            // SYNCED FILES in its Review shows the conflict and settles it.
            return "synced file conflict: \(files). Settle it in Review."
        }
        switch asker {
        case .dialog: return nil
        case .agent(let caller, _): return await agentKeeps(workspace, caller: caller)
        // The agent's turn is over: it counts like any other agent there, should it work again.
        case .turnEnded: return await agentKeeps(workspace, caller: nil)
        }
    }

    /// Returns why a Delete an agent asked for after its merge keeps the workspace.
    ///
    /// That is what the Merge dialog would have shown the user to agree to lose. Agent files not carried
    /// keep it for every Merge (``DeleteFacts/lostAgentFiles``).
    ///
    /// - Parameters:
    ///   - workspace: The merged workspace.
    ///   - caller: The pane of the agent that asks now: its working is the call itself; `nil` counts every
    ///     agent.
    /// - Returns: One sentence; `nil` when the workspace may go.
    private func agentKeeps(_ workspace: WorkspaceModel, caller: String?) async -> String? {
        guard let project else { return nil }
        await notesReady()
        let notes = notes(of: workspace).count
        if notes > 0 {
            return "It has " + ReviewNaming.plural(notes, "unsent review note", "unsent review notes") + "."
        }
        if hasWorkingAgent(in: workspace, besides: caller) { return "An agent in it is working." }
        do {
            let nested = project.inventory.map { project.nested(in: $0, of: workspace.path) } ?? []
            let status = try await project.services.git.status(in: workspace.path).excluding(nested: nested)
            let files = status.changes.map(\.path)
            guard files.isEmpty else { return "Uncommitted files: " + files.sorted().joined(separator: ", ") + "." }
        } catch {
            return ProjectStore.message(of: error)
        }
        return nil
    }

    /// What changed in a workspace since a dialog read it, `nil` when nothing did.
    ///
    /// - Parameters:
    ///   - tip: The branch tip the dialog saw, `nil` to skip the check.
    ///   - uncommitted: Uncommitted paths the dialog showed.
    ///   - now: The workspace read again.
    ///   - unmerged: Commits allowed to be missing from the target.
    ///   - target: The branch the workspace went into.
    /// - Returns: One sentence on what changed, `nil` when nothing did.
    static func changeSince(
        tip: String?,
        uncommitted: [String],
        now: CopyFacts,
        unmerged: Int,
        target: String
    ) -> String? {
        let added = Set(now.uncommitted).subtracting(uncommitted)
        if !added.isEmpty {
            return "New uncommitted files: " + added.sorted().joined(separator: ", ")
        }
        if let tip, now.status.head != tip {
            return "The branch got new commits."
        }
        if now.commits.count > unmerged {
            return ReviewNaming.plural(now.commits.count, "commit is", "commits are") + " not in \(target)."
        }
        return nil
    }

    /// Remembers the branch tip that went in and the target's commit that holds it, so the row says
    /// "merged" until the branch moves on or the target loses that commit.
    ///
    /// - Parameters:
    ///   - workspace: The workspace merged.
    ///   - merged: The tip that went in; `nil` reads the branch as it is now, as after a rebase.
    ///   - target: Where it went.
    private func markMerged(_ workspace: WorkspaceModel, tip merged: String?, into target: MergeTarget) async {
        guard let project else { return }
        do {
            let git = project.services.git
            var tip = merged
            if tip == nil { tip = try await git.status(in: workspace.path).head }
            let commit =
                target.checkout == .inFolder
                ? try await git.status(in: target.folder).head
                : try await git.revision(target.revision, in: target.folder)
            workspace.markMerged(tip: tip, commit: commit)
        } catch {
            Self.log.error("Reading the merged tip failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Conflicting files with the number of conflicts in each, read from git's trial merge into `target`:
    /// the branch checked out in `folder`, or a branch checked out nowhere.
    func conflictFiles(
        _ paths: [String],
        branch: String,
        into target: String = "HEAD",
        counted: Bool,
        in folder: URL
    ) async -> [ConflictFile] {
        guard counted, let project else { return paths.map { ConflictFile(path: $0, conflicts: nil) } }
        let git = project.services.git
        do {
            let check = try await git.checkMerge(branch, into: target, in: folder)
            guard let tree = check.tree else { return paths.map { ConflictFile(path: $0, conflicts: nil) } }
            var files: [ConflictFile] = []
            for path in paths {
                let data = try await git.fileContents(path, at: .ref(tree), in: folder)
                let count = data.flatMap { String(data: $0, encoding: .utf8) }.map(ReviewNaming.conflictCount(in:))
                files.append(ConflictFile(path: path, conflicts: count.flatMap { $0 > 0 ? $0 : nil }))
            }
            return files
        } catch {
            Self.log.error("Counting conflicts failed: \(String(describing: error), privacy: .private)")
            return paths.map { ConflictFile(path: $0, conflicts: nil) }
        }
    }

    /// Asks the workspace's agent to bring the target in and resolve the conflicts, then shows its tab.
    ///
    /// Synced files get the target's lines between conflict markers first, as `merge_workspace` gives
    /// them, so the agent settles them in the files; when that fails nothing is sent and the project's notice
    /// says why.
    package func askAgentToResolve() async {
        guard case .conflict(let facts) = dialog, let project, !isRunning else { return }
        // A project of a workspace of several repositories has no agent of its own: the workspace's resolves.
        let holder = facts.group ?? facts.workspace
        guard let pane = runningAgent(of: holder), project.tab(of: pane) != nil else {
            tellAgentNotRunning(in: holder)
            return
        }
        closeDialog()
        var marked: [String] = []
        let synced = facts.files.filter(\.isAgentFile).map(\.path)
        if !synced.isEmpty {
            isRunning = true
            let written = await joinIntoWorkspace(synced, of: facts.workspace)
            isRunning = false
            guard let written else { return }
            marked = written
        }
        // Re-check after await: the agent may have exited or its tab closed meanwhile.
        guard pane.exit == nil, let tab = project.tab(of: pane) else {
            tellAgentNotRunning(in: holder)
            return
        }
        let prompt = ReviewNaming.resolvePrompt(
            branch: facts.branch,
            target: facts.target,
            files: facts.files,
            marked: marked,
            in: facts.workspace.path
        )
        project.activate(tab)
        if center?.sendToAgent?(project, pane, prompt) != true {
            notice = .failure(title: "Not sent", detail: "The terminal of \(holder.name) is not ready yet.")
        }
    }

    private func tellAgentNotRunning(in workspace: WorkspaceModel) {
        let agent = AgentKind.defaultAgent.name
        notice = .failure(
            title: "\(agent) is not running",
            detail: "Start \(agent) in \(workspace.name), then ask again."
        )
    }

    // MARK: - Push and pull request

    /// The branch type a `ws-N` branch is offered when Settings list it.
    private static let defaultBranchType = "feature"

    /// The name the branch has on origin: its upstream's, else its own; local and origin names are one.
    func remoteBranch(of workspace: WorkspaceModel, upstream: String?) -> String {
        if let upstream { return ReviewNaming.remoteBranch(fromUpstream: upstream) }
        return workspace.branch ?? workspace.folderName
    }

    /// The name a workspace's branch has or would get on origin, for menu hints.
    package func plannedRemoteBranch(of workspace: WorkspaceModel) -> String {
        let upstream = target === workspace ? targetFacts?.status.upstream : nil
        return remoteBranch(of: workspace, upstream: upstream)
    }

    /// True for a branch New workspace made without a name: `ws-N`.
    static func isUnnamed(_ branch: String) -> Bool {
        branch.hasPrefix("ws-") && Int(branch.dropFirst("ws-".count)) != nil
    }

    /// Returns the name offered for a `ws-N` branch before its first push: `type/slug` of the session
    /// title, or `type/ws-N` without one; `nil` when the branch has a name.
    package func proposedBranchName(for workspace: WorkspaceModel) -> BranchProposal? {
        guard canPush(workspace), let branch = workspace.branch, Self.isUnnamed(branch) else { return nil }
        let types = project?.app?.settings.branchTypes ?? BranchName.defaultTypes
        let type = types.contains(Self.defaultBranchType) ? Self.defaultBranchType : types.first
        let title = project?.tab(for: workspace)?.agentPane?.sessionTitle
        let slug = title.map { BranchName.slug(from: $0) } ?? ""
        return BranchProposal(
            current: branch,
            type: type,
            name: slug.isEmpty ? branch : slug,
            sessionTitle: slug.isEmpty ? nil : title
        )
    }

    /// Checks whether `name` can be the branch of `workspace` here and on origin.
    ///
    /// A name other than the branch's own must be free locally too, since the branch is renamed to it. In a
    /// workspace of several repositories it must be free in every project, and a taken one names the project.
    /// A taken name comes with a free one next to it, such as `feature/login-redirect-2`.
    package func checkBranchName(_ name: String, for workspace: WorkspaceModel) async -> PushNameCheck {
        guard let project else { return .free }
        let places =
            isGroup(workspace)
            ? project.groupMembers(of: workspace).map { member in
                BranchNamePlace(
                    project: member.place.name,
                    folder: member.place.folder,
                    mainBranch: member.store.main.branch,
                    checksOrigin: true
                )
            }
            : [BranchNamePlace(project: nil, folder: project.project.root, mainBranch: mainBranch, checksOrigin: true)]
        return await project.checkBranchName(name, renaming: workspace.branch, in: places)
    }

    /// Why `name` cannot be the workspace's branch for its first push, `nil` when it can.
    func branchNameProblem(_ name: String, for workspace: WorkspaceModel) async -> String? {
        await checkBranchName(name, for: workspace).problem(for: name)
    }

    /// Why a rename did not happen.
    enum RenameStop {
        /// The name cannot be used, or the workspace changed meanwhile.
        case name(String)
        /// The branch is in use: ``renameRefusal(of:)``.
        case busy(String)
    }

    /// Returns why the branch of `workspace` must not be renamed now, `nil` when it may
    /// (``ProjectStore/renameRefusal(of:)``).
    package func renameRefusal(of workspace: WorkspaceModel) -> String? {
        project?.renameRefusal(of: workspace)?.sentence
    }

    /// Renames the workspace's local branch to `name` unless it has that name, after checking the name
    /// is free here and on origin and the branch is not in use; returns why it did not, `nil` when the
    /// branch is called `name`.
    private func rename(_ workspace: WorkspaceModel, from current: String, to name: String) async throws
        -> RenameStop?
    {
        guard let project else { throw CancellationError() }
        if let problem = await branchNameProblem(name, for: workspace) { return .name(problem) }
        guard name != current else { return nil }
        // Re-check after await: the workspace may have been deleted or switched branches meanwhile, or
        // its agent woken up.
        guard isCurrent(workspace), workspace.branch == current else {
            return .name("\(workspace.name) changed meanwhile. Try again.")
        }
        if let refusal = renameRefusal(of: workspace) { return .busy(refusal) }
        try await project.renameBranch(of: workspace, from: current, to: name)
        return nil
    }

    /// Gives a not yet pushed branch its name, here and on origin, then pushes it and sets the upstream.
    ///
    /// The name must be free locally and on origin; the local branch is renamed (`git branch -m`) before
    /// the push, so the branch has one name in both places. A workspace of several repositories renames it in
    /// every project, all or none, then pushes each project with commits.
    ///
    /// - Parameters:
    ///   - workspace: The workspace whose branch is pushed.
    ///   - type: Branch type, such as `feature`; `nil` for none.
    ///   - name: The rest of the name; it is made a slug.
    /// - Returns: True when the branch went to origin.
    @discardableResult
    package func renameAndPush(_ workspace: WorkspaceModel, type: String?, name: String) async -> Bool {
        guard canPush(workspace), !isRunning else { return false }
        let newName = BranchName.compose(type: type, name: name)
        // A workspace of several repositories renames the branch in every project first.
        if isGroup(workspace) { return await pushGroup(workspace, renamingTo: newName) }
        if let stopped = stoppedRefusal(of: workspace, title: "Not pushed") {
            notice = stopped
            return false
        }
        isRunning = true
        defer { isRunning = false }
        do {
            let facts = try await copyFacts(of: workspace, base: mainBranch)
            guard let branch = facts.branch else {
                notice = .failure(title: "Not pushed", detail: "\(workspace.name) has no branch checked out.")
                return false
            }
            if let upstream = facts.status.upstream {
                let remote = ReviewNaming.remoteBranch(fromUpstream: upstream)
                notice = .failure(title: "Not renamed", detail: "\(branch) is on origin as \(remote) already.")
                return false
            }
            switch try await rename(workspace, from: branch, to: newName) {
            case .name(let problem)?:
                notice = .failure(title: "Not pushed", detail: problem)
                return false
            case .busy(let refusal)?:
                notice = .failure(title: "Not renamed", detail: refusal)
                return false
            case nil:
                break
            }
            try await pushBranch(newName, as: newName, in: workspace)
            notice = .pushed(
                remoteBranch: newName,
                localBranch: newName,
                workspace: workspace.path
            )
            if target === workspace { reload() }
            return true
        } catch {
            notice = .failure(title: "Push failed", detail: Self.pushMessage(error))
            return false
        }
    }

    /// Pushes a workspace branch to origin under its own name and sets the upstream.
    ///
    /// A first push of a `ws-N` branch, or under a name origin already uses, opens Create pull request
    /// instead, where the branch gets its name.
    package func push(_ workspace: WorkspaceModel) async {
        guard canPush(workspace), !isRunning else { return }
        if isGroup(workspace) {
            await pushGroup(workspace)
            return
        }
        if let stopped = stoppedRefusal(of: workspace, title: "Not pushed") {
            notice = stopped
            return
        }
        isRunning = true
        do {
            let facts = try await copyFacts(of: workspace, base: mainBranch)
            guard let branch = facts.branch else {
                isRunning = false
                notice = .failure(title: "Not pushed", detail: "\(workspace.name) has no branch checked out.")
                return
            }
            let remote = remoteBranch(of: workspace, upstream: facts.status.upstream)
            if facts.status.upstream == nil {
                let problem =
                    Self.isUnnamed(branch)
                    ? "\(branch) has no name yet." : await branchNameProblem(remote, for: workspace)
                if let problem {
                    isRunning = false
                    notice = .failure(title: "Not pushed", detail: problem + " Pick a name for it.")
                    await beginPullRequest(workspace)
                    return
                }
            }
            try await pushBranch(branch, as: remote, in: workspace)
            isRunning = false
            notice = .pushed(
                remoteBranch: remote,
                localBranch: branch,
                workspace: workspace.path
            )
            if target === workspace { reload() }
        } catch {
            isRunning = false
            notice = .failure(title: "Push failed", detail: Self.pushMessage(error))
        }
    }

    /// The notice that refuses a push or a pull request while a merge or rebase stopped in the workspace;
    /// `nil` when none did.
    private func stoppedRefusal(of workspace: WorkspaceModel, title: String) -> ReviewNotice? {
        workspace.stoppedOperation.map { .failure(title: title, detail: FinishBlock.stopped($0).reason + ".") }
    }

    private func pushBranch(_ branch: String, as remote: String, in workspace: WorkspaceModel) async throws {
        guard let project else { return }
        try await project.services.git.push(
            PushRequest(branch: branch, remoteBranch: remote, setUpstream: true),
            in: workspace.path
        )
    }

    static func pushMessage(_ error: any Error) -> String {
        switch error {
        case GitError.pushRejected(.needsUpdate), GitError.pushRejected(.staleLease):
            "origin has commits this branch does not have. Bring them in first, then push again."
        default:
            // A refusal of origin's own reads as everywhere else: in origin's words.
            ProjectStore.message(of: error)
        }
    }

    /// The open (or draft) pull request of a workspace branch, `nil` when it has none.
    package func openPullRequest(of workspace: WorkspaceModel) -> ReviewPullRequest? {
        guard let found = pullRequests[Self.key(workspace)], found.state == .open || found.state == .draft else {
            return nil
        }
        return found
    }

    /// Opens the Create pull request dialog and checks whether `gh` is ready; nothing when a PR is open.
    package func beginPullRequest(_ workspace: WorkspaceModel) async {
        if isGroup(workspace) {
            await beginGroupPullRequests(workspace)
            return
        }
        guard canPush(workspace), let project, openPullRequest(of: workspace) == nil else { return }
        if let stopped = stoppedRefusal(of: workspace, title: "No pull request") {
            notice = stopped
            return
        }
        do {
            let base = baseBranch(of: workspace)
            let facts = try await copyFacts(of: workspace, base: base)
            guard let branch = facts.branch else {
                notice = .failure(title: "No pull request", detail: "\(workspace.name) has no branch checked out.")
                return
            }
            let isPushed = facts.status.upstream != nil
            let proposal = isPushed ? nil : proposedBranchName(for: workspace)
            let remote = proposal?.branch ?? remoteBranch(of: workspace, upstream: facts.status.upstream)
            let refs = await project.branchRefs()
            let repository = await originName()
            let title =
                project.tab(for: workspace)?.agentPane?.sessionTitle
                ?? (facts.commits.count == 1 ? facts.commits[0].subject : workspace.name)
            // Re-check after await: the workspace may have been deleted meanwhile.
            guard isCurrent(workspace) else { return }
            github = .checking
            // Shown once gh answers, if it does soon: a red line coming after the dialog opened would grow it.
            let checking = Task { await checkGitHub(in: workspace.path) }
            await DialogOpening.wait(for: checking)
            guard isCurrent(workspace) else { return }
            show(
                .pullRequest(
                    PullRequestFacts(
                        workspace: workspace,
                        localBranch: branch,
                        remoteBranch: remote,
                        isPushed: isPushed,
                        title: title,
                        body: ReviewNaming.pullRequestBody(commits: facts.commits),
                        bases: Self.pullRequestBases(refs, busy: project.busyBranches, main: base, excluding: remote),
                        defaultBase: base,
                        repository: repository,
                        proposal: proposal
                    )
                )
            )
            await checking.value
        } catch {
            notice = .failure(title: "No pull request", detail: ProjectStore.message(of: error))
        }
    }

    /// The base list of the Create pull request dialog: free branches (``freeRefs(_:busy:)``) with `main`.
    ///
    /// `main` stays even when it is busy: a child workspace's pull request goes into its parent's branch,
    /// checked out in the parent workspace.
    static func pullRequestBases(
        _ refs: [BranchRef],
        busy: BusyBranches,
        main: String,
        excluding remote: String
    ) -> [BaseBranch] {
        var busy = busy
        busy.workspaces.remove(main)
        return bases(freeRefs(refs, busy: busy), main: main, excluding: remote)
    }

    /// Branches a pull request can go into: `main` first, other local branches, then origin's without
    /// `remote`; busy ones are already left out of `refs` by ``freeRefs(_:busy:)``.
    static func bases(_ refs: [BranchRef], main: String, excluding remote: String) -> [BaseBranch] {
        let local = refs.filter { $0.kind == .local }
        let remotes = refs.filter { ref in
            guard ref.kind == .remote, !ref.name.hasSuffix("/HEAD") else { return false }
            return ReviewNaming.remoteBranch(fromUpstream: ref.name) != remote
        }
        let mainFirst = local.filter { $0.name == main } + local.filter { $0.name != main }
        return mainFirst.map { BaseBranch(name: $0.name, isRemote: false, isDefault: $0.name == main) }
            + remotes.map { BaseBranch(name: $0.name, isRemote: true, isDefault: false) }
    }

    /// Checks `gh` again, after the user signed in.
    package func checkGitHub(in folder: URL) async {
        guard let github = services?.github else { return }
        self.github = .checking
        do {
            let availability = try await github.availability(in: folder)
            self.github =
                switch availability {
                case .notInstalled: .notInstalled
                case .signedOut: .signedOut
                case .ready: .ready
                }
        } catch is CancellationError {
            return
        } catch {
            Self.log.error("Checking gh failed: \(String(describing: error), privacy: .private)")
            self.github = .failed(Self.gitHubMessage(error))
        }
    }

    /// `github.com/owner/repo` of origin, `nil` without one.
    func originName(in folder: URL? = nil) async -> String? {
        guard let project else { return nil }
        do {
            let url = try await project.services.git.remoteURL(name: "origin", in: folder ?? project.project.root)
            return url.map(ReviewNaming.displayName(ofRemoteURL:))
        } catch {
            Self.log.error("Reading origin's URL failed: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    /// Pushes the branch if needed, then opens the pull request through `gh`.
    ///
    /// A branch that is not pushed yet takes `remoteBranch` as its one name: the local branch is renamed
    /// to it first when it differs, after checking it is free here and on origin.
    ///
    /// - Parameters:
    ///   - remoteBranch: The branch's name here and on origin; used only when the branch is not pushed yet.
    ///   - title: Title of the pull request.
    ///   - body: Description.
    ///   - base: Branch it goes into: local `main` or remote `origin/main`.
    ///   - isDraft: Opens it as a draft.
    package func createPullRequest(remoteBranch: String, title: String, body: String, base: String, isDraft: Bool)
        async
    {
        guard case .pullRequest(let facts) = dialog, github == .ready, !isRunning else { return }
        let generation = dialogGeneration
        let workspace = facts.workspace
        let name = remoteBranch.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        isRunning = true
        defer { isRunning = false }
        do {
            let head = facts.isPushed ? facts.remoteBranch : name
            let baseName = ReviewNaming.remoteBranch(fromUpstream: base)
            if !facts.isPushed {
                let stop: RenameStop? =
                    head == baseName
                    ? .name("\(head) is the base of the pull request.")
                    : try await rename(workspace, from: facts.localBranch, to: head)
                switch stop {
                case .name(let problem)?:
                    notice = .failure(title: "Pick another name", detail: problem)
                    return
                case .busy(let refusal)?:
                    notice = .failure(title: "Not renamed", detail: refusal)
                    return
                case nil:
                    break
                }
                updatePullRequestFacts(generation) { $0.localBranch = head }
            }
            let local = facts.isPushed ? facts.localBranch : head
            try await pushBranch(local, as: head, in: workspace)
            if !facts.isPushed { updatePullRequestFacts(generation) { $0.isPushed = true } }
            let draft = PullRequestDraft(base: baseName, head: head, title: title, body: body, isDraft: isDraft)
            guard let github = services?.github else { return }
            let created = try await github.createPullRequest(draft, in: workspace.path)
            pullRequests[Self.key(workspace)] = ReviewPullRequest(created)
            closeDialog(ifStill: generation)
            notice = .pullRequestOpened(
                number: created.number,
                url: created.url,
                remoteBranch: head,
                base: draft.base,
                isDraft: isDraft
            )
            if target === workspace { reload() }
        } catch {
            notice = .failure(title: "Pull request not created", detail: Self.gitHubMessage(error))
        }
    }

    /// Keeps the open Create pull request dialog's facts in step after a rename or a push, so a retry
    /// after a failure starts from where the branch is now; the dialog itself stays as the user left it.
    private func updatePullRequestFacts(_ generation: Int, _ change: (inout PullRequestFacts) -> Void) {
        guard dialogGeneration == generation, case .pullRequest(var facts) = dialog else { return }
        change(&facts)
        facts.remoteBranch = facts.localBranch
        facts.proposal = nil
        dialog = .pullRequest(facts)
    }

    static func gitHubMessage(_ error: any Error) -> String {
        switch error {
        case GitHubError.notInstalled: "GitHub CLI is not installed: brew install gh"
        case GitHubError.signedOut: "GitHub CLI is not signed in: gh auth login"
        case GitHubError.commandFailed(_, let message): message
        case GitHubError.timedOut: "gh took too long to answer"
        case GitHubError.unexpectedOutput: "gh answered something unexpected"
        default: pushMessage(error)
        }
    }
}

extension ReviewPullRequest {
    init(_ pullRequest: PullRequest) {
        let state: State =
            switch pullRequest.state {
            case .open: pullRequest.isDraft ? .draft : .open
            case .closed: .closed
            case .merged: .merged
            }
        self.init(number: pullRequest.number, url: pullRequest.url, state: state)
    }
}
