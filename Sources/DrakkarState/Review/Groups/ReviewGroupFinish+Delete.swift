import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// A workspace of a folder of several repositories as Delete would remove it: each project's worktree by
/// the rules of its own repository, then the folder.
package struct GroupDeleteFacts {
    /// The workspace's row in the folder's project.
    package var workspace: WorkspaceModel
    package var group: WorkspaceGroup
    /// Every project's worktree but the root's own, as its repository's removal sees it.
    package var members: [ProjectRemoval]
    /// The root's own worktree, the folder itself, when the root is a repository.
    package var root: ProjectRemoval?
    /// Files in the folder of a root without git that no project holds and that are no link to the root:
    /// they keep the folder, the projects' worktrees go.
    package var keptFiles: [String]
    /// What Delete does unless the user picks otherwise: the branches as Settings say, nothing confirmed.
    package var defaultChoice: RemovalChoice
    /// The folder of the subagent's copy of the workspace this Delete removes, the row `workspace` standing
    /// for it; `nil` for the workspace itself.
    package var copyFolder: URL?
    /// The key of what this Mac's host read for a workspace's Delete (``GroupDeleteDialogFacts/key``); `nil` for a
    /// subagent's copy, which the window reads.
    var hostKey: String?

    /// Every removal in the order it runs: the projects first, the root's own worktree last.
    package var removals: [ProjectRemoval] { members + (root.map { [$0] } ?? []) }

    /// Every worktree the removals take, the copies inside them too.
    var removedFolders: [URL] { removals.flatMap(\.snapshot.members).map(\.path) }

    /// What the removals read, as the host compares and plans them.
    var read: GroupRemovalRead {
        let part = { (removal: ProjectRemoval) in
            GroupRemovalPart(projectRoot: removal.projectRoot, base: removal.base, snapshot: removal.snapshot)
        }
        return GroupRemovalRead(members: members.map(part), root: root.map(part), keptFiles: keptFiles)
    }

    /// Returns what the removal needs before it can run with `choice`: every project's confirmations in one
    /// summary, blocked when any project is.
    package func outcome(for choice: RemovalChoice) -> DeleteOutcome {
        read.outcome(choice)
    }
}

/// Why Delete of a workspace of several repositories does not run.
struct GroupDeleteRefusal: Error, UserFacingError {
    let reason: String

    var sentence: String { reason }
}

// A workspace of several repositories is deleted by this Mac's host: the dialog shows what the host reads, adding the
// agents of its tabs, and the Delete the user confirms runs only while every project is no riskier than the dialog
// showed. The window retires the tabs when the host asks before the folders go and shows how it ended, with Undo.
extension ReviewGroupFinish {
    // MARK: - Workspace of several repositories

    /// Reads what Delete of a workspace of several repositories shows and removes, through this Mac's host.
    ///
    /// A project git no longer lists is left out: its record goes with the workspace.
    ///
    /// - Parameter workspace: The workspace's row in the folder's project.
    /// - Returns: The facts, `nil` when the row is no such workspace.
    /// - Throws: Why the host could not read them.
    package func groupDeleteFacts(of workspace: WorkspaceModel) async throws -> GroupDeleteFacts? {
        guard let project, let app, let group = project.groupFinishRecords.workspaceGroup(of: workspace) else {
            return nil
        }
        let request = try await groupDeleteRequest(of: workspace, group: group, caller: "")
        let answer = try await app.deletes.hostDeletes(on: project.services).groupFacts(request)
        // Re-check after await: the workspace may have gone meanwhile.
        guard isCurrent(workspace) else { return nil }
        switch answer {
        case .facts(let read): return groupDeleteFacts(read, of: workspace)
        case .refused(let refusal): throw GroupDeleteRefusal(reason: refusal.reason)
        }
    }

    /// The dialog's facts of `workspace` from what this Mac's host read, with the agent of its tab.
    private func groupDeleteFacts(_ read: GroupDeleteDialogFacts, of workspace: WorkspaceModel) -> GroupDeleteFacts {
        let folder = PathKey.normalized(read.group.folder)
        let tabs = project?.tabs.filter { PathKey.normalized($0.workspacePath) == folder } ?? []
        let removal = { (part: GroupRemovalPart) -> ProjectRemoval? in
            let snapshot = part.snapshot
            guard let removed = snapshot.targetMember else { return nil }
            return ProjectRemoval(
                projectRoot: part.projectRoot,
                base: part.base,
                removed: removed,
                children: snapshot.members.filter { !snapshot.isTarget($0) },
                teardown: snapshot.teardown,
                agent: tabs.first?.primaryKind,
                agentBusy: tabs.contains(where: \.isBusy),
                snapshot: snapshot
            )
        }
        return GroupDeleteFacts(
            workspace: workspace,
            group: read.group,
            members: read.read.members.compactMap(removal),
            root: read.read.root.flatMap(removal),
            keptFiles: read.read.keptFiles,
            defaultChoice: read.defaultChoice,
            hostKey: read.key
        )
    }

    /// What this Mac's host needs of the Delete of the workspace of several repositories `group` that only the window
    /// knows: each project's layout, settings and running setups, the tabs, the folder's projects.
    func groupDeleteRequest(of workspace: WorkspaceModel, group: WorkspaceGroup, caller: String) async throws
        -> GroupDeleteRequest
    {
        guard let project, let app else { throw CancellationError() }
        // The host names a deleted workspace to its creator by the names it keeps: a rename a moment ago goes first.
        await project.flushPreferences(through: app.preferencesFlush)
        await app.groupCopies.sendRecordsToHost()
        var members: [GroupDeleteTold.Member] = []
        for member in group.members {
            let store = groupStore(at: member.project)
            let context =
                store.map { $0.removalContext(base: member.base) }
                ?? RemovalContext.at(member.project, base: member.base, app: app, services: project.services)
            let layout: WorktreeLayout
            if let known = context.layout {
                layout = known
            } else {
                layout = try await project.services.worktrees.layout(for: member.project, settings: app.settings)
            }
            let key = PathKey.normalized(member.worktree)
            let row = store?.workspace(at: member.worktree)
            members.append(
                GroupDeleteTold.Member(
                    project: member.project,
                    layout: layout,
                    preferences: context.preferences,
                    // The tip a squash took: at it the branch's commits are in the base although git's history says
                    // not.
                    mergedTip: store?.copies.first { PathKey.normalized($0.path) == key }?.mergedTip,
                    toolName: row.flatMap { row in store?.toolName(of: row) },
                    runningSetups: context.runningSetups,
                    runningFullSetups: context.runningFullSetups.sorted(),
                    tabFolders: context.tabPaths.sorted()
                )
            )
        }
        let told = GroupDeleteTold(
            name: workspace.name,
            branchChoice: app.settings.defaultBranchChoice,
            agentTokens: app.agentTokens.sorted(),
            rootIsRepository: project.repository.isGit,
            rootProjects: project.repository.projects.map(\.path),
            rootPreferences: app.preferencesApp.preferences(for: group.root),
            members: members
        )
        return GroupDeleteRequest(group: group.id, caller: caller, told: told)
    }

    /// Deletes a workspace of several repositories as the user confirmed `facts`: every project's worktree,
    /// each through its own repository's plan and teardown, then the folder; all into one trash batch, so
    /// one Undo brings the whole workspace back.
    ///
    /// This Mac's host reads everything again first. When a project now holds work or is busy beyond what `facts`
    /// showed, or needs a confirmation `choice` lacks, nothing is removed. A project whose removal stops keeps the
    /// folder and stays in the workspace.
    ///
    /// - Parameters:
    ///   - facts: What the user saw.
    ///   - choice: What the user confirmed and what happens to the branches; it applies to every project.
    package func runGroupDelete(_ facts: GroupDeleteFacts, choice: RemovalChoice) async {
        guard facts.copyFolder == nil else {
            await runGroupCopyDelete(facts, choice: choice)
            return
        }
        let workspace = facts.workspace
        let key = PathKey.normalized(workspace.path)
        guard let project, app != nil, !isRunning, let hostKey = facts.hostKey else { return }
        guard project.groupRemovals.finishingByUser.insert(key).inserted else {
            notice = ReviewFinish.busyNotice(workspace, "not deleted")
            return
        }
        isRunning = true
        defer {
            isRunning = false
            project.groupRemovals.finishingByUser.remove(key)
        }
        // The Add would keep the record of a workspace gone; while Delete holds it, no Add starts.
        if let hold = project.groupRemovals.removalHold(
            of: workspace,
            folders: facts.removedFolders,
            group: facts.group.id,
            checking: .running,
            agreedUnsaved: []
        ) {
            notice = .failure(title: "\(workspace.name) not deleted", detail: hold.notice)
            return
        }
        let confirmed = GroupDeleteConfirmation(key: hostKey, read: facts.read, choice: choice)
        await deleteGroupInHost(workspace, group: facts.group, caller: "", confirmed: confirmed)
    }

    /// What became of a Delete of a workspace of several repositories asked of this Mac's host.
    enum GroupDeleteAsk {
        /// The host answered.
        case done(GroupDeleteDone)
        /// The host's answer was lost.
        case lost(ReviewFinish.LostDelete)
        /// It was not asked: the notice says why.
        case notAsked
    }

    /// Asks this Mac's host to delete the workspace of several repositories `group` and shows how it ended: as the user
    /// `confirmed` it, or, without, as the agent `caller` asks, through `run` when given.
    @discardableResult
    func deleteGroupInHost(
        _ workspace: WorkspaceModel,
        group: WorkspaceGroup,
        caller: String,
        confirmed: GroupDeleteConfirmation?,
        run: HostGroupDeleteRun? = nil
    ) async -> GroupDeleteAsk {
        guard let project, let app else { return .notAsked }
        let request: GroupDeleteRequest
        do {
            request = try await groupDeleteRequest(of: workspace, group: group, caller: caller)
        } catch {
            notice = .failure(title: "\(workspace.name) not deleted", detail: ErrorText.of(error))
            return .notAsked
        }
        // Re-check after await: the workspace may have gone meanwhile.
        guard isCurrent(workspace) else {
            notice = .failure(title: "\(workspace.name) not deleted", detail: WorkspaceHold.gone.notice)
            return .notAsked
        }
        let id = UUID()
        finish.askedInHost.insert(id)
        finish.deletingInHost[id] = DeletingInHost(
            workspace: workspace,
            group: group,
            byUser: confirmed != nil,
            byAgent: confirmed == nil
        )
        // Its notice is read as the reason it stopped: an older one must not pass for it.
        notice = nil
        let ask: HostGroupDeleteRun =
            run ?? { request, id throws(HostError) in
                try await app.deletes.hostDeletes(on: project.services).groupDelete(
                    request,
                    id: id,
                    undo: app.trash.undo,
                    confirmed: confirmed
                )
            }
        let done: GroupDeleteDone
        do {
            done = try await ask(request, id)
        } catch {
            let lost = await finish.failedInHost(id, error, name: workspace.name)
            if case .notReached(let reason) = lost {
                notice = .failure(title: "\(workspace.name) not deleted", detail: reason)
            }
            return .lost(lost)
        }
        let retired = finish.answered(id)
        switch done.outcome {
        case .kept(let refusal):
            if let retired { await app.deletes.restoreRetiredTabs(batch: retired.batch, in: retired.folders) }
            if let approval = done.approval {
                notice = .failure(title: "\(workspace.name) not deleted: it changed", detail: approval.change)
            } else {
                notice = .failure(title: "\(workspace.name) not deleted", detail: refusal.notice)
            }
        case .removed(let removal):
            await show(
                removal,
                of: workspace,
                group: group,
                retired: retired?.folders,
                byAgent: confirmed == nil
            )
        case .deferred:
            break
        }
        return .done(done)
    }

    /// Shows what this Mac's host removed of a workspace of several repositories, project by project: the notice with
    /// Undo, the trash mirrored, the record read again, the agents of the folders that stayed back.
    func show(
        _ removal: GroupRemoval,
        of workspace: WorkspaceModel,
        group: WorkspaceGroup,
        retired: [URL]?,
        byAgent: Bool
    ) async {
        guard let project, let app else { return }
        let batch = removal.batch
        let worktrees = retired ?? removal.combined.folders + [group.folder]
        let keys = Set(worktrees.map(PathKey.normalized))
        // The host asked no one before the folders went: a window that follows no news retires the tabs now.
        if retired == nil { app.deletes.retireGroup(keys, batch: batch) }
        let wasMerged = workspace.isMerged
        let (firstProblem, stayed) = report(removal, of: workspace, group: group, byAgent: byAgent)
        if !removal.folderStays {
            let undo = app.trash.holds(batch) ? batch : nil
            project.noteWorkspaceDeleted(at: PathKey.normalized(workspace.path), batch: undo, wasMerged: wasMerged)
            for copy in project.copies where keys.contains(PathKey.normalized(copy.path)) {
                if target === copy { delegate?.pick(project.main) }
                delegate?.forget(copyAt: copy.path)
            }
        }
        // The host keeps the record of what stayed, or forgot it.
        await app.groupCopies.reload()
        // The members first: the root makes records from the markers they list.
        for store in project.memberProjects + [project] { await store.refreshGit() }
        await project.groupFinishRecords.syncGroupModels(listed: nil)
        notice =
            notice ?? firstProblem
            ?? deletedNotice(removal, of: workspace, stayed: stayed, byAgent: byAgent, app: app)
        // A folder that stayed keeps its agents, stopped.
        await app.deletes.restoreRetiredTabs(batch: batch, in: worktrees)
    }

    /// Shows what this Mac's host removed of a workspace of several repositories its agent left to the end of its
    /// turn: a plain success has no notice, and none offers Undo.
    func showAfterTurn(_ removal: GroupRemoval, of workspace: WorkspaceModel, group: WorkspaceGroup, retired: [URL]?)
        async
    {
        // The Delete's notice is rewritten once it ends: only the last take is shown.
        await holdingNotices {
            await show(removal, of: workspace, group: group, retired: retired, byAgent: true)
            if case .deleted(let title, let detail, let kind, let output, _)? = notice {
                notice =
                    kind == .byAgent && detail.isEmpty
                    ? nil
                    : .deleted(title: title, detail: detail, kind: kind, output: output, undo: nil)
            }
        }
        if target != nil { reload() }
    }

    /// The notice of a Delete of a workspace of several repositories that went through, with Undo while the trash
    /// holds what it took.
    private func deletedNotice(
        _ removal: GroupRemoval,
        of workspace: WorkspaceModel,
        stayed: [String],
        byAgent: Bool,
        app: any ReviewGroupFinishApp
    ) -> ReviewNotice {
        let name = workspace.name
        let batch = removal.batch
        var details = stayed
        if !removal.keptFiles.isEmpty {
            details.insert("Not deleted: " + removal.keptFiles.joined(separator: ", "), at: 0)
        }
        let isPartial = removal.folderStays || !details.isEmpty
        return .deleted(
            title: removal.folderStays ? "Deleted \(name); its folder stays" : "\(name) deleted",
            detail: details.joined(separator: " "),
            kind: isPartial ? .partial : byAgent ? .byAgent : .byUser,
            output: nil,
            undo: app.trash.holds(batch) ? DeleteUndo(batch: batch, name: name) : nil
        )
    }

    /// Mirrors what each project's removal trashed and tells what it did: a project's failure is kept for the end, the
    /// root's own removal and the folder say theirs last.
    private func report(
        _ removal: GroupRemoval,
        of workspace: WorkspaceModel,
        group: WorkspaceGroup,
        byAgent: Bool
    ) -> (firstProblem: ReviewNotice?, stayed: [String]) {
        guard let app, let project else { return (nil, []) }
        let trashed = TrashedGroup(
            record: group,
            rootProjects: project.repository.projects.map(\.path),
            rootPreferences: app.preferencesApp.preferences(for: group.root)
        )
        var firstProblem: ReviewNotice?
        var stayed: [String] = []
        for part in removal.parts {
            app.trash.keepElsewhere(
                part.result.trashed,
                batch: removal.batch,
                undo: app.trash.undo,
                group: trashed,
                on: app.deletes.serverDeletes(on: project.services)
            )
            groupStore(at: part.projectRoot)?.groupRemovals.noteRemoval(part.result)
            notice = nil
            guard !part.isRoot else {
                _ = finish.report(part.result, name: workspace.name, target: part.base, byAgent: byAgent, undo: nil)
                continue
            }
            _ = finish.report(
                part.result,
                name: "\(workspace.name) in \(part.repository)",
                target: part.base,
                byAgent: byAgent,
                undo: nil
            )
            if case .failure = notice { firstProblem = firstProblem ?? notice }
            if case .deleted(_, let detail, .partial, _, _) = notice { stayed.append(detail) }
        }
        if !(removal.parts.last?.isRoot ?? false) { notice = nil }
        if case .notUnlinked(let reason) = removal.folder {
            notice = .failure(title: "\(workspace.name): its folder stays", detail: reason)
        } else if case .failed(let reason) = removal.folder {
            notice = .failure(title: "\(workspace.name): its folder stays", detail: reason)
        }
        return (firstProblem, stayed)
    }

    /// Reads the facts for the Delete dialog, and again right before Delete; `nil`, with a notice when git
    /// failed, when there is nothing to delete.
    package func freshGroupDeleteFacts(of workspace: WorkspaceModel) async -> GroupDeleteFacts? {
        do {
            return try await groupDeleteFacts(of: workspace)
        } catch {
            notice = .failure(title: "\(workspace.name) not deleted", detail: ErrorText.of(error))
            return nil
        }
    }

    /// The store that reads the repository at `root`: the folder's own or a member.
    func groupStore(at root: URL) -> (any ReviewGroupFinishProject)? {
        guard let project else { return nil }
        let key = PathKey.normalized(root)
        return ([project] + project.memberProjects).first { PathKey.normalized($0.project.root) == key }
    }

    /// The steps of every project, the root's own last; a confirmation `choice` lacks or a blocked project
    /// gives why not.
    static func plans(
        of facts: GroupDeleteFacts,
        choice: RemovalChoice
    ) -> Result<[[RemovalStep]], GroupDeleteRefusal> {
        facts.read.plans(choice).mapError { GroupDeleteRefusal(reason: $0.reason) }
    }

    /// Returns what got riskier in any project since `old` was shown, `nil` when nothing did.
    static func change(
        of fresh: GroupDeleteFacts,
        since old: GroupDeleteFacts,
        choice: RemovalChoice
    ) -> String? {
        fresh.read.change(since: old.read, choice: choice)
    }
}
