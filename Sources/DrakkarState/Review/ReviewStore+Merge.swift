import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

// The Merge of a workspace of one repository runs on this Mac's host (`workspace.merge`): it reads what the dialog
// shows, checks everything again right before git, merges, carries the synced files and runs the Delete after it. The
// window shows the dialog, its refusals and conflicts, marks the workspace merged and tells how it went.
extension ReviewStore {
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

    /// Reads what a Merge of `workspace` goes by, as this Mac's host reads it: the Merge dialog shows it.
    ///
    /// - Returns: The facts with the default messages; `nil` when the workspace has no branch checked out.
    /// - Throws: git's error, or why the host could not be asked.
    func mergeFacts(of workspace: WorkspaceModel) async throws -> MergeFacts? {
        guard let project, let app = project.app else { throw CancellationError() }
        // A base checked out nowhere is merged into only once read as a local branch: the menu reads the same.
        await project.readLocalBranches()
        let request = try await mergeRequest(of: workspace, caller: "")
        let read: MergeDialogFacts
        switch try await app.hostDeletes(of: project).mergeFacts(request) {
        case .facts(let facts): read = facts
        case .noBranch: return nil
        case .failed(let failure): throw failure.git ?? HostReadFailure(description: failure.reason)
        }
        return MergeFacts(
            read: windowSpelling(read),
            of: workspace,
            unsentNotes: notes(of: workspace).count,
            unsaved: project.unsavedFiles(at: [PathKey.normalized(workspace.path)], nested: true)
        )
    }

    /// `read` with its target's folder as the lists spell it: the host spells it as git does (`/private/var/…`).
    func windowSpelling(_ read: MergeDialogFacts) -> MergeDialogFacts {
        var read = read
        read.into.folder = listedPath(of: read.into.folder)
        return read
    }

    /// What this Mac's host needs of a Merge of `workspace` that only the window knows: as for its Delete, with the
    /// session's title and the names the window gives the project's folders.
    func mergeRequest(of workspace: WorkspaceModel, caller: String) async throws -> MergeRequest {
        let delete = try await deleteRequest(of: workspace, caller: caller)
        return MergeRequest(
            project: delete.project,
            layout: delete.layout,
            workspace: delete.workspace,
            caller: caller,
            told: delete.told,
            sessionTitle: project?.tab(for: workspace)?.agentPane?.sessionTitle,
            names: project?.mergePlaceNames() ?? [:],
            parentName: project?.mergeParent(of: workspace)?.name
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

    /// Returns why the merge into `target` does not run, `nil` when it does: the Merge row of Review's menu says it.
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
            return .parentStopped(parent: parent.name, kind: stopped.kind)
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
        guard Self.sameTarget(project.mergeTarget(of: workspace), facts.into), isCurrent(workspace) else {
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
        await merge(facts, way: way, deleteAfter: deleteAfter, generation: generation)
    }

    /// True when the window's target and the one the host read are the same branch in the same place: the host spells
    /// the folders as git does.
    static func sameTarget(_ one: MergeTarget, _ other: MergeTarget) -> Bool {
        one.branch == other.branch && one.isParent == other.isParent && one.checkout == other.checkout
            && PathKey.normalized(one.folder) == PathKey.normalized(other.folder)
    }

    /// Closes the Merge dialog of a merge it asked for while that dialog is still the one shown.
    private func dismiss(_ generation: Int) {
        closeDialog(ifStill: generation)
    }

    /// What the user's merge asked of this Mac's host.
    struct DialogMerge {
        /// What the dialog showed.
        var facts: MergeFacts
        var way: MergeWay
        var deleteAfter: Bool
        /// The Delete after the merge, named in the host's ask before its folders go.
        var delete = UUID()
        /// The dialog that asked.
        var generation: Int
        /// The synced files' choices of Conflicts, written by the host right before git.
        var synced: SyncedChoices?
    }

    /// Runs the user's merge in this Mac's host once the workspace is claimed for it: the dialog shown as `generation`
    /// asked for it.
    ///
    /// - Parameters:
    ///   - facts: What the dialog showed.
    ///   - way: Merge commit, squash or rebase.
    ///   - deleteAfter: Deletes the workspace after a clean merge.
    ///   - generation: The dialog that asked.
    ///   - synced: The synced files' choices of Conflicts, written by the host once every check passed, right before
    ///     git.
    /// - Returns: How it ended; the notices tell the user the same.
    @discardableResult
    func merge(
        _ facts: MergeFacts,
        way: MergeWay,
        deleteAfter: Bool,
        generation: Int,
        synced: SyncedChoices? = nil
    ) async -> MergeEnd {
        guard let project, let app = project.app else { return .stopped(nil) }
        let asked = DialogMerge(
            facts: facts,
            way: way,
            deleteAfter: deleteAfter,
            generation: generation,
            synced: synced
        )
        let workspace = facts.workspace
        let request: MergeRequest
        do {
            request = try await mergeRequest(of: workspace, caller: "")
        } catch {
            let detail = ProjectStore.message(of: error)
            notice = .failure(title: "Nothing merged", detail: detail)
            return .stopped(detail)
        }
        // Re-check after await: the dialog may have been closed or the workspace deleted meanwhile.
        guard dialogGeneration == generation, isCurrent(workspace) else { return .stopped(nil) }
        if deleteAfter {
            askedInHost.insert(asked.delete)
            deletingInHost[asked.delete] = DeletingInHost(
                workspace: workspace,
                byUser: true,
                agreedUnsaved: Set(facts.unsavedInWorkspace.map(\.id)),
                mergedInto: facts.into
            )
        }
        let id = UUID()
        let params = MergeParams(
            request: request,
            way: way,
            message: facts.message,
            squashMessage: facts.squashMessage,
            deleteAfter: deleteAfter,
            delete: asked.delete,
            confirmed: MergeConfirmation(key: facts.key, target: facts.target, agreed: facts.uncommittedInWorkspace),
            synced: synced?.resolutions ?? [],
            id: id
        )
        // Closing the dialog from here on stops the merge up to right before git.
        mergingInHost = (dialog: generation, id: id)
        let done: MergeDone
        do {
            defer { if mergingInHost?.id == id { mergingInHost = nil } }
            done = try await app.hostDeletes(of: project).merge(params, undo: app.trash.undo)
        } catch {
            dismiss(generation)
            let detail = ProjectStore.message(of: error)
            await lostMerge(of: workspace, error, delete: deleteAfter ? asked.delete : nil)
            return .stopped(detail)
        }
        if deleteAfter, !done.outcome.wentIn { forget(asked.delete) }
        return await take(done.outcome, of: asked)
    }

    /// Shows how the host's merge the dialog asked for ended: its refusal in the dialog, its conflicts, or what
    /// followed a merge that went in.
    private func take(_ outcome: MergeEnded, of asked: DialogMerge) async -> MergeEnd {
        let generation = asked.generation
        switch outcome {
        case .stopped(let stop) where stop.byAsker:
            // The dialog that asked closed: nothing went, and nothing tells of it.
            return .stopped(nil)
        case .stopped(let stop):
            return show(stop, of: asked)
        case .failed(let failure):
            await asked.synced?.written()
            dismiss(generation)
            let detail = failure.git.map(ProjectStore.message(of:)) ?? failure.reason
            notice = .failure(title: "Merge failed", detail: detail)
            await project?.refreshGit()
            return .stopped(detail)
        case .syncedChanged(let changed):
            await asked.synced?.changed(changed)
            return .stopped(nil)
        case .conflicted(let files, let withUncommitted, _, let written):
            if written { await asked.synced?.written() }
            // Re-check after await: the merge dialog may have been closed meanwhile.
            guard dialogGeneration == generation else { return .stopped(nil) }
            let conflict = Self.conflict(
                asked.facts,
                files: files,
                withUncommittedChanges: withUncommitted,
                way: asked.way,
                deleteAfter: asked.deleteAfter
            )
            show(.conflict(conflict))
            return .conflicted(conflict)
        case .merged(let went), .alreadyMerged(let went):
            await asked.synced?.written()
            dismiss(generation)
            let merged = await finishMerged(
                asked.facts,
                went,
                deleteAfter: asked.deleteAfter,
                delete: asked.delete,
                asker: .dialog(generation: generation)
            )
            return .merged(merged)
        case .notCarried(let reason):
            notice = .failure(title: "Nothing merged", detail: reason)
            return .stopped(reason)
        }
    }

    /// Shows why the host's merge the dialog asked for did not run: the dialog closes when what it showed changed, and
    /// shows the refusal from now on.
    private func show(_ stop: MergeStop, of asked: DialogMerge) -> MergeEnd {
        let detail = stop.git.map(ProjectStore.message(of:)) ?? stop.reason
        if stop.closesDialog { dismiss(asked.generation) }
        if let refusal = stop.refusal, dialogGeneration == asked.generation {
            var refused = asked.facts
            refused.refusal = refusal
            if let count = stop.uncommittedInTarget { refused.uncommittedInTarget = count }
            dialog = .merge(refused)
        }
        notice = .failure(title: "Nothing merged", detail: detail)
        return .stopped(detail)
    }

    /// Shows a merge this Mac's host did not answer: one whose outcome is unknown may have gone in, and its Delete
    /// after it may have run (``failedInHost(_:_:name:)`` says so); one that never reached the host merged nothing.
    func lostMerge(of workspace: WorkspaceModel, _ error: HostError, delete: UUID?) async {
        if let delete { _ = await failedInHost(delete, error, name: workspace.name) }
        if error == .outcomeUnknown {
            // The Delete's notice says the workspace may be deleted, which says more.
            if delete == nil {
                notice = .failure(
                    title: "\(workspace.name) may be merged",
                    detail: HostErrorText.sentence(.outcomeUnknown)
                )
            }
        } else {
            notice = .failure(title: "Merge failed", detail: ProjectStore.message(of: error))
        }
        await project?.refreshGit()
    }

    /// Forgets the Delete `id` a merge asked for that did not go in: the host ran none.
    private func forget(_ id: UUID) {
        askedInHost.remove(id)
        deletingInHost[id] = nil
    }

    /// What "Can't merge cleanly" shows for a merge of `facts` that stops on `files`, with what Resolve myself
    /// goes on with: the way, Delete workspace after merge and the messages the Merge dialog left.
    static func conflict(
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

    /// Marks the workspace merged as the host read it, shows what its carry did, takes the Delete after it and tells
    /// how it went.
    ///
    /// - Parameters:
    ///   - facts: What the merge went by.
    ///   - went: What the host did.
    ///   - deleteAfter: True when a Delete after the merge was asked for.
    ///   - delete: The id of that Delete.
    ///   - asker: Who asked.
    /// - Returns: What followed the merge.
    func finishMerged(
        _ facts: MergeFacts,
        _ went: MergeWent,
        deleteAfter: Bool,
        delete: UUID,
        asker: MergeAsker
    ) async -> MergedWorkspace {
        guard let project else { return MergedWorkspace() }
        let workspace = facts.workspace
        if let tip = went.tip { workspace.markMerged(tip: tip, commit: went.commit) }
        // Told even when reading the merge commit failed: the merge went through.
        project.noteMergedInBacklog(workspace, commit: workspace.mergeCommit)
        var merged = MergedWorkspace()
        merged.agentFiles = await countMergeCarry(went.carried, of: workspace)
        merged.stash = went.stash
        // The Delete's notice becomes the merged one: only the last take is shown.
        await holdingNotices {
            if deleteAfter {
                // From here on a notice is the Delete's: one shown before must not pass for it.
                notice = nil
                switch await takeDelete(went.deleted, delete: delete, of: facts) {
                case .deleted: merged.deleted = true
                case .kept(let reason): merged.kept = reason
                case .unknown: merged.deleteUnknown = true
                }
            }
            if !deleteAfter || merged.deleted || notice == nil {
                // A workspace gone meanwhile leaves no notice of a Delete: the merge itself is told.
                tellMerged(
                    facts,
                    deleted: merged.deleted,
                    stash: merged.stash,
                    agentFiles: merged.agentFiles,
                    deletesAfterTurn: Self.deletesAfterTurn(facts, asker: asker),
                    commit: went.commit ?? went.tip
                )
            } else if let stash = merged.stash {
                addToKeptNotice(Self.stashSentence(stash))
            }
        }
        await project.refreshGit()
        if target != nil { reload() }
        return merged
    }

    /// Shows what the host's carry after the merge did of the workspace's synced files.
    ///
    /// A carry that left conflicts keeps its own notice, which names them.
    ///
    /// - Parameters:
    ///   - carried: What the host carried.
    ///   - workspace: The merged workspace.
    ///   - byUser: True for a carry the agent's merge asked for, whose notice shows even when nothing went.
    /// - Returns: How many files it carried into the target, which the merged notice counts; none when the carry keeps
    ///   its own notice.
    func showMergeCarry(_ carried: CarriedAgentFiles, of workspace: WorkspaceModel, byUser: Bool = false) -> Int {
        guard let project else { return 0 }
        // A carry went to the base the host read: the files are synced there, as a check that carried says.
        if project.copies.contains(where: { $0 === workspace }) {
            workspace.syncsAgentFiles = true
            workspace.agentFilesElsewhere = false
        }
        project.showCarry(carried.carry, of: workspace.path, name: workspace.name, base: carried.base, byUser: byUser)
        return byUser ? carried.carry.carried.count : takeShownCarry(of: workspace)
    }

    /// The synced files a merge carried, counted into its notice rather than shown on their own.
    ///
    /// The host carries them right after the merge; a check of the window's, which runs after each refresh, may carry
    /// them first once it sees the branch in its target, and the host then carries nothing: the checks under way end
    /// before the count, and the carry one of them made counts the same.
    ///
    /// - Parameters:
    ///   - carried: What the host carried; `nil` when it carried nothing.
    ///   - workspace: The merged workspace.
    /// - Returns: How many files went into the target; none when the carry keeps its own notice.
    private func countMergeCarry(_ carried: CarriedAgentFiles?, of workspace: WorkspaceModel) async -> Int {
        guard let project else { return 0 }
        return await project.holdingNotices {
            await project.agentFileCheckTask?.value
            if let carried { return showMergeCarry(carried, of: workspace) }
            return takeShownCarry(of: workspace)
        }
    }

    /// Takes the shown carry of the workspace's synced files into the merged notice.
    ///
    /// Only a carry into its base without conflicts: one with conflicts keeps its own notice, which names them.
    ///
    /// - Returns: How many files it carried; none when no such carry is shown.
    private func takeShownCarry(of workspace: WorkspaceModel) -> Int {
        guard let project, let shown = project.agentFilesCarry, shown.copy == workspace.path,
            shown.carry.direction == .toBase, shown.carry.conflicts.isEmpty
        else { return 0 }
        project.takeAgentFilesCarry()
        return shown.carry.carried.count
    }

    /// Ends the Delete `id` after the merge of `facts` and shows how the host ran it; `nil` when it ran none.
    ///
    /// - Returns: Whether the workspace went.
    func takeDelete(_ done: DeleteDone?, delete id: UUID, of facts: MergeFacts) async -> DeleteAfterMerge {
        let retired = answered(id)
        guard let done else {
            // No end of it comes: the host ran no Delete.
            askedInHost.remove(id)
            return .kept(nil)
        }
        return await take(done, retired: retired, of: facts)
    }

    /// True when an agent merged its own workspace with delete, which goes once its turn ends, unless an
    /// agent file the merge did not carry keeps it.
    static func deletesAfterTurn(_ facts: MergeFacts, asker: MergeAsker) -> Bool {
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
        deletesAfterTurn: Bool = false,
        commit: String?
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
            deletesAfterTurn: deletesAfterTurn,
            commit: commit
        )
    }

    /// ` Your changes stay in stash abcdef1.`, added to a Delete notice after a merge that kept them there.
    private static func stashSentence(_ stash: String) -> String {
        " Your changes stay in stash \(stash.prefix(7))."
    }

    /// Shows how the host's Delete after the merge of `facts` ended: why the workspace stays, or what went, with Undo.
    ///
    /// - Returns: Whether the workspace went.
    private func take(_ done: DeleteDone, retired: DeletingInHost.Retired?, of facts: MergeFacts) async
        -> DeleteAfterMerge
    {
        guard let project, let app = project.app else { return .kept(nil) }
        let workspace = facts.workspace
        if let carried = done.carried {
            project.showCarry(carried.carry, of: workspace.path, name: workspace.name, base: carried.base)
        }
        switch done.outcome {
        case .kept(let refusal):
            if let retired { await app.restoreRetiredTabs(batch: retired.batch, in: retired.folders) }
            // Gone from the list meanwhile: nothing of it is shown any more.
            guard isCurrent(workspace) else { return .kept(nil) }
            guard let files = refusal.agentFiles else { return keep(workspace, refusal.reason, merged: true) }
            // Its own notice, with Open in Review: `keep` would replace it with a plain failure.
            notice = .keptAgentFiles(
                title: Self.keptTitle(workspace.name, merged: true),
                detail: refusal.reason,
                workspace: listedPath(of: files.worktree),
                file: files.file
            )
            return .kept(refusal.reason)
        case .removed(let result, let batch):
            let target = done.target ?? facts.target
            let removed = HostRemoval(result: result, batch: batch, folders: done.folders, target: target)
            guard let reason = await take(removed, of: workspace, retired: retired != nil) else { return .deleted }
            return .kept(reason)
        }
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
            Self.log.error("Counting conflicts failed", error: error)
            return paths.map { ConflictFile(path: $0, conflicts: nil) }
        }
    }
}

/// Why this Mac's host could not read something, in its words.
struct HostReadFailure: Error, CustomStringConvertible {
    let description: String
}

extension MergeEnded {
    /// True when the branch went in, or was in already: a Delete after it was asked of the host.
    var wentIn: Bool {
        switch self {
        case .merged, .alreadyMerged: true
        case .stopped, .failed, .conflicted, .syncedChanged, .notCarried: false
        }
    }
}
