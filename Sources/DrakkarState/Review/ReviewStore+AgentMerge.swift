import DrakkarCore
import DrakkarServices
import Foundation

/// Who runs a merge: the Merge dialog, or an agent through `merge_workspace`.
enum MergeAsker {
    /// The Merge dialog shown as `generation`; closing it drops the merge's dialogs.
    case dialog(generation: Int)
    /// An agent, which gets the outcome as the tool's answer; the user sees the notices.
    ///
    /// `caller` is the id of its pane (`X-Drakkar-Agent`): its own working is the call itself.
    /// `deletesAfterTurn` when it merges its own workspace with delete, which goes once its turn ends.
    case agent(caller: String, deletesAfterTurn: Bool = false)
    /// The Delete an agent asked for with its own workspace's merge, once its turn in `pane` ended: that
    /// agent counts as working again should it be.
    case turnEnded(pane: String)

    /// The pane of the agent the deletion is for, whose tab stays when its own workspace goes; `nil` for
    /// the dialog.
    var caller: String? {
        switch self {
        case .dialog: nil
        case .agent(let caller, _): caller
        case .turnEnded(let pane): pane
        }
    }
}

/// How a merge ended.
enum MergeEnd {
    /// Nothing merged, for the reason given; `nil` when the dialog closed or the workspace went meanwhile.
    case stopped(String?)
    /// Nothing merged: git's trial merge or the agent-file check found these conflicts.
    case conflicted(ConflictFacts)
    case merged(MergedWorkspace)
}

/// What followed a merge that went in.
struct MergedWorkspace {
    var deleted = false
    /// Why a Delete asked for after the merge kept the workspace; `nil` when it went, was not asked for,
    /// or the workspace went meanwhile.
    var kept: String?
    /// Agent files carried into the target.
    var agentFiles = 0
    /// The stash commit the target's uncommitted changes stay in when they could not come back.
    var stash: String?
}

/// A Delete waiting for the end of the turn of the agent that merged or deleted its own workspace.
struct DeferredDelete {
    /// The workspace that goes.
    var workspace: WorkspaceModel
    /// What its Delete after a merge goes by; `nil` for a workspace of several repositories, whose Delete
    /// reads every project again.
    var facts: MergeFacts?
    /// The workspace's tabs at the merge: one opened since is the user's new work, which stays.
    var tabs: Set<UUID>
    /// False for a Delete by itself (`delete_workspace`), not after a merge.
    var merged = true
    /// How the branch got into its target: at a tip a squash took, the branch goes only at that tip.
    var way = MergeWay.mergeCommit
}

/// Whether a Delete after a merge removed the workspace.
enum DeleteAfterMerge {
    case deleted
    /// Kept, for the reason given; `nil` when the workspace went meanwhile.
    case kept(String?)
}

extension ConflictFile {
    /// `src/a.swift (2 conflicts)`, `CLAUDE.md (synced file)`: how the conflict notice and the agent's
    /// answer list it.
    var label: String {
        if isAgentFile { return "\(path) (synced file)" }
        guard let conflicts else { return path }
        return "\(path) (" + ReviewNaming.plural(conflicts, "conflict", "conflicts") + ")"
    }
}

/// What `merge_workspace` did, for the agent's answer.
struct AgentMerge {
    enum Outcome: Equatable {
        /// The branch went in: its commits, touching `files` files.
        case merged(commits: Int, files: Int)
        /// The branch was in the target already; at most its agent files were carried.
        case alreadyMerged
        /// Nothing merged: these files conflict; `withUncommittedChanges` when only the target's
        /// uncommitted changes are in the way.
        case conflict([ConflictFile], withUncommittedChanges: Bool)
        /// Nothing merged, for this reason.
        case refused(String)

        /// True when the branch went in now.
        var isMerged: Bool {
            if case .merged = self { return true }
            return false
        }
    }

    var outcome: Outcome
    /// The workspace's name in Drakkar's tools, such as `login-form`.
    var workspace: String
    /// The branch it merges into.
    var target: String
    /// The folder of the workspace.
    var folder: URL
    /// Agent files carried into the target.
    var carried = 0
    /// Agent files left uncarried, with why.
    var notCarried: [AgentFileConflict] = []
    /// Agent files that got the target's lines between conflict markers, relative to ``folder``.
    var markers: [String] = []
    var deleted = false
    /// True when the workspace is the caller's own and goes once the caller's turn ends.
    var deletesAfterTurn = false
    /// True when Drakkar removes the merged workspace by itself: an agent asked for it and no Delete was.
    var deletesByItself = false
    /// Why the workspace stayed although Delete was asked for.
    var kept: String?
    /// The stash commit the target's uncommitted changes stay in.
    var stash: String?
}

extension ReviewStore {
    /// Merges `workspace` for an agent's `merge_workspace` as Merge in Review does with its defaults: a
    /// merge commit with the prefilled message or the agent's title, the same checks before, the agent
    /// files carried after.
    ///
    /// No dialog opens: the user sees the same notices as after a Merge in Review. Where Review would
    /// ask, the safe side is taken: a workspace with uncommitted changes or a working agent is not
    /// merged, and Delete keeps one with anything the Merge dialog would have listed as lost. Agent
    /// files both sides changed in the same lines get the target's lines between conflict markers in the
    /// workspace, as Update project does, so the agent can settle them; until it does, merging again is
    /// refused. A workspace merged already only carries its agent files. The caller's own workspace is
    /// deleted only once its turn ends (``runDeferredDelete(afterTurnOf:)``).
    ///
    /// - Parameters:
    ///   - workspace: The workspace to merge.
    ///   - deleteAfter: Deletes it and its branch afterwards when nothing would be lost.
    ///   - title: What the branch did, in place of the message's default subject; `nil` keeps it.
    ///   - caller: The id of the calling agent's pane.
    /// - Returns: What happened, for the agent's answer.
    func mergeForAgent(_ workspace: WorkspaceModel, deleteAfter: Bool, title: String?, caller: String) async
        -> AgentMerge
    {
        let into = mergeTarget(of: workspace)
        var report = AgentMerge(
            outcome: .refused(""),
            workspace: project?.toolName(of: workspace) ?? workspace.name,
            target: into.branch,
            folder: workspace.path
        )
        guard let project, canMerge(workspace) else {
            return refuse(&report, "\(workspace.name) is not a workspace: only workspaces merge.")
        }
        // Its projects merge together through ``mergeGroupForAgent(_:deleteAfter:caller:)``.
        if isGroup(workspace) {
            return refuse(&report, "\(workspace.name) holds several projects: they merge together, by project.")
        }
        if let reason = detachedParentRefusal(of: workspace, into: into) { return refuse(&report, reason) }
        if let open = openDialogName(of: workspace) {
            return refuse(&report, "\(workspace.name) is open in Review's \(open) dialog.")
        }
        let busy = busyAgents(in: workspace, besides: caller)
        if !busy.isEmpty {
            return refuse(&report, Self.busyRefusal(of: workspace, statuses: busy.map(\.displayStatus)))
        }
        guard !isRunning else {
            return refuse(&report, "Review is running another merge, push or delete. Try again when it is done.")
        }
        let key = PathKey.normalized(workspace.path)
        guard project.finishingByUser.insert(key).inserted else {
            return refuse(&report, "It is being merged or removed right now. Try again when that is done.")
        }
        isRunning = true
        defer {
            isRunning = false
            project.finishingByUser.remove(key)
        }
        return await mergeClaimed(workspace, deleteAfter: deleteAfter, title: title, caller: caller, report: report)
    }

    /// Returns why `merge_workspace` leaves a child alone while its parent is on a detached HEAD, `nil`
    /// otherwise: Merge would go into `into`, the main checkout, in the parent's place.
    private func detachedParentRefusal(of workspace: WorkspaceModel, into: MergeTarget) -> String? {
        guard !into.isParent, project?.mergeParent(of: workspace) != nil else { return nil }
        // Not named: on a detached HEAD its name is its ws-N folder, which agents are never shown.
        return "\(workspace.name)'s parent workspace has no branch checked out, so the merge would go into "
            + "\(into.name) instead. Try again once the parent is back on its branch."
    }

    /// True when an agent pane of `workspace` other than the caller's works or waits; `nil` counts all.
    func hasWorkingAgent(in workspace: WorkspaceModel, besides caller: String?) -> Bool {
        !busyAgents(in: workspace, besides: caller).isEmpty
    }

    /// The agent panes of `workspace` other than the caller's that work or wait, for the workspaces they
    /// created too; `nil` counts all.
    func busyAgents(in workspace: WorkspaceModel, besides caller: String?) -> [PaneModel] {
        (project?.tabs(for: workspace) ?? []).flatMap(\.orderedPanes).filter { pane in
            pane.agentID != caller && pane.kind.isAgent && pane.displayStatus.isBusy
        }
    }

    /// Why `merge_workspace` or `delete_workspace` leaves `workspace` alone while its agents are busy with
    /// `statuses`.
    static func busyRefusal(of workspace: WorkspaceModel, statuses: [AgentStatus]) -> String {
        let tasks = statuses.compactMap(\.onlyBackgroundTasks)
        if !tasks.isEmpty, tasks.count == statuses.count {
            return "\(workspace.name)'s agent still runs \(backgroundPhrase(tasks.reduce(BackgroundTaskCounts(), +)))."
        }
        guard statuses.allSatisfy(\.waitsOnlyForWorkspaces) else {
            return "\(workspace.name)'s agent is still working."
        }
        // Each child holds one agent only, so the agents' counts add up to the workspaces they wait for.
        let workspaces = statuses.reduce(0) { sum, status in
            guard case .waiting(_, _, let count) = status else { return sum }
            return sum + count
        }
        let count = workspaces == 1 ? "1 workspace" : "\(workspaces) workspaces"
        return "\(workspace.name)'s agent is waiting for \(count)."
    }

    /// `a background shell`, `2 background shells`, or `3 background tasks` for tasks of several kinds.
    private static func backgroundPhrase(_ tasks: BackgroundTaskCounts) -> String {
        let kinds = tasks.kinds
        let noun = kinds.count == 1 ? kinds[0].noun : BackgroundTaskKind.other.noun
        return tasks.total == 1 ? "a background \(noun)" : "\(tasks.total) background \(noun)s"
    }

    /// The Review dialog open about `workspace`, `Merge`, `Conflicts` or `Delete`; `nil` when none is.
    ///
    /// A merge under it would leave the dialog showing what is no longer so.
    func openDialogName(of workspace: WorkspaceModel) -> String? {
        switch dialog {
        case .merge(let facts) where facts.workspace === workspace: "Merge"
        case .conflict(let facts) where facts.workspace === workspace: "Merge"
        case .conflicts(let facts) where facts.workspace === workspace: "Conflicts"
        case .delete(let facts) where facts.workspace === workspace: "Delete"
        case .groupMerge(let facts) where facts.workspace === workspace: "Merge"
        case .groupPullRequest(let facts) where facts.workspace === workspace: "Create pull requests"
        default: nil
        }
    }

    /// True when `caller` is the pane of an agent in `workspace`.
    func isOwn(_ workspace: WorkspaceModel, caller: String) -> Bool {
        project?.tabs(for: workspace).contains { $0.orderedPanes.contains { $0.agentID == caller } } ?? false
    }

    /// Reads, checks and merges the workspace once it is claimed for the merge.
    private func mergeClaimed(
        _ workspace: WorkspaceModel,
        deleteAfter: Bool,
        title: String?,
        caller: String,
        report: AgentMerge
    ) async -> AgentMerge {
        var report = report
        let facts: MergeFacts
        let uncommitted: [String]
        do {
            // Before its uncommitted files: the agent told to commit them would commit the user's unfinished
            // merge, and a rebase stopped there has no branch checked out.
            if let stopped = try await project?.services.git.operationInProgress(in: workspace.path) {
                return refuse(&report, Self.stoppedRefusal(of: workspace, stopped))
            }
            guard let read = try await mergeFacts(of: workspace) else {
                return refuse(&report, "\(workspace.name) has no branch checked out.")
            }
            facts = read
            uncommitted = try await uncommittedFiles(of: workspace)
        } catch {
            return refuse(&report, ProjectStore.message(of: error))
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return refuse(&report, "\(workspace.name) is gone.") }
        if let reason = detachedParentRefusal(of: workspace, into: facts.into) { return refuse(&report, reason) }
        report.target = facts.target
        if let reason = await refusal(of: facts, uncommitted: uncommitted) { return refuse(&report, reason) }
        // Nothing listed is agreed to be lost: a Delete afterwards keeps a workspace with uncommitted files.
        var agreed = facts
        agreed.uncommittedInWorkspace = []
        if let title {
            agreed.message = ChildMergeMessage(branch: facts.branch, target: facts.target, subject: title).text
        }
        // The caller's own workspace goes after its turn: deleting it now would end the call.
        let own = deleteAfter && isOwn(workspace, caller: caller)
        report =
            facts.commits.isEmpty
            ? await carryMerged(agreed, deleteAfter: deleteAfter && !own, caller: caller, report: report)
            : await mergeCommits(
                agreed,
                deleteAfter: deleteAfter && !own,
                asker: .agent(caller: caller, deletesAfterTurn: own),
                report: report
            )
        let wentIn = report.outcome == .alreadyMerged || report.outcome.isMerged
        if own, wentIn, report.notCarried.isEmpty {
            let tabs = project.map { Set($0.tabs(for: workspace).map(\.id)) } ?? []
            deferredDeletes[caller] = DeferredDelete(workspace: workspace, facts: agreed, tabs: tabs)
            report.deletesAfterTurn = true
        }
        // An agent's workspace goes once merged and idle (``ProjectStore/scheduleMergeChecks(after:)``).
        report.deletesByItself =
            !deleteAfter && workspace.createdBy == .agent && report.outcome.isMerged && !report.deleted
            && !workspace.cameBackFromTrash
        return report
    }

    /// Merges the workspace's commits and tells what followed.
    private func mergeCommits(_ facts: MergeFacts, deleteAfter: Bool, asker: MergeAsker, report: AgentMerge) async
        -> AgentMerge
    {
        var report = report
        switch await merge(facts, way: .mergeCommit, deleteAfter: deleteAfter, asker: asker) {
        case .stopped(let reason?):
            // The merge's own notice says why.
            report.outcome = .refused(reason)
        case .stopped(nil):
            return refuse(&report, "\(facts.workspace.name) changed while the merge started. Try again.")
        case .conflicted(let conflict):
            return await conflicted(conflict, report: report)
        case .merged(let merged):
            report.outcome = .merged(commits: facts.commits.count, files: facts.fileCount)
            report.carried = merged.agentFiles
            report.deleted = merged.deleted
            report.kept = merged.kept
            report.stash = merged.stash
            if !merged.deleted { await markOpenConflicts(of: facts.workspace, into: &report) }
        }
        return report
    }

    /// The workspace's uncommitted files, the worktrees nested in it left out.
    private func uncommittedFiles(of workspace: WorkspaceModel) async throws -> [String] {
        guard let project else { throw CancellationError() }
        let nested = project.inventory.map { project.nested(in: $0, of: workspace.path) } ?? []
        return try await project.services.git.status(in: workspace.path).excluding(nested: nested).changes
            .map(\.path).sorted()
    }

    /// Why `merge_workspace` leaves `workspace` alone while `stopped` waits there for the user.
    static func stoppedRefusal(of workspace: WorkspaceModel, _ stopped: GitOperation) -> String {
        let what = stopped.isMerge ? "A merge of \(stopped.incoming)" : "A rebase onto \(stopped.incoming)"
        return "\(what) is stopped halfway in \(workspace.name): the user finishes or aborts it in Review. "
            + "Try again once it is done."
    }

    /// Returns why an agent's merge does not run: a parent with uncommitted changes, uncommitted changes
    /// of the workspace's own, conflict markers left in its agent files, no commits of its own; `nil`
    /// when it runs.
    private func refusal(of facts: MergeFacts, uncommitted: [String]) async -> String? {
        let workspace = facts.workspace
        if let refusal = facts.refusal { return refusal.reason }
        if !uncommitted.isEmpty {
            return "\(workspace.name) has uncommitted changes: " + uncommitted.joined(separator: ", ")
                + ". Commit them first."
        }
        if workspace.syncsAgentFiles, let project {
            let marked = await project.agentFilesWithMarkers(of: workspace)
            if !marked.isEmpty {
                return "Conflict markers are still in " + marked.joined(separator: ", ")
                    + ". Settle them, then merge again."
            }
        }
        // A workspace merged already only carries its agent files.
        guard facts.commits.isEmpty, !workspace.isMerged else { return nil }
        return "\(workspace.name) has no commits to merge."
    }

    /// Refuses the merge with a notice of why.
    private func refuse(_ report: inout AgentMerge, _ reason: String) -> AgentMerge {
        notice = .failure(title: "\(report.workspace) not merged", detail: reason)
        report.outcome = .refused(reason)
        return report
    }

    /// Tells the conflicts nothing was merged for; agent files, when they alone stop it, get the target's
    /// lines between conflict markers for the agent to settle.
    private func conflicted(_ conflict: ConflictFacts, report: AgentMerge) async -> AgentMerge {
        var report = report
        report.outcome = .conflict(conflict.files, withUncommittedChanges: conflict.withUncommittedChanges)
        let agentFiles = conflict.files.filter(\.isAgentFile).map(\.path)
        // With code conflicts too nothing changes: the agent merges the target in first, then asks again.
        if !agentFiles.isEmpty, !conflict.files.contains(where: { !$0.isAgentFile }) {
            report.markers = await joinIntoWorkspace(agentFiles, of: conflict.workspace) ?? []
        }
        notice = .failure(
            title: "Not merged: \(conflict.workspace.name) can’t merge cleanly into \(conflict.target)",
            detail: "Conflicts: " + conflict.files.map(\.label).joined(separator: ", ") + "."
        )
        return report
    }

    /// For a workspace merged already: carries its agent files that are not in the target yet, then
    /// deletes it when asked and nothing is left open.
    private func carryMerged(_ facts: MergeFacts, deleteAfter: Bool, caller: String, report: AgentMerge) async
        -> AgentMerge
    {
        var report = report
        report.outcome = .alreadyMerged
        guard let project else { return report }
        let workspace = facts.workspace
        // Files made from another base go nowhere: Review does not carry them either.
        if workspace.syncsAgentFiles, !workspace.agentFilesElsewhere,
            await project.uncarriedAgentFiles(of: workspace).keepsCopy || !workspace.agentFileConflicts.isEmpty
        {
            // Its notice is read as the reason the carry failed: an older one must not pass for it.
            project.notice = nil
            guard let carry = await project.carryAgentFiles(of: workspace, .toBase) else {
                var reason = "Its synced files were not carried."
                if case .failure(_, let detail)? = project.notice {
                    reason = "Its synced files were not carried: \(detail)"
                }
                report.outcome = .refused(reason)
                return report
            }
            report.carried = carry.carried.count
            await markOpenConflicts(of: workspace, into: &report)
        }
        guard deleteAfter, report.notCarried.isEmpty else { return report }
        switch await deleteMerged(facts, caller: caller) {
        case .deleted: report.deleted = true
        case .kept(let reason): report.kept = reason
        }
        return report
    }

    /// Deletes a merged workspace by the checks of a Delete after a merge, with the notices it gives.
    ///
    /// - Parameters:
    ///   - facts: The merge's facts.
    ///   - caller: The calling agent's pane; the deletion stops when another agent there works.
    ///   - afterTurn: The deletion its own agent asked for, at the end of its turn: the strip under the
    ///     agent's last answer says it, so a plain success has no notice and none offers Undo.
    ///   - waiting: The Delete deferred to that turn's end, when it was not asked for with a merge.
    /// - Returns: Whether the workspace went.
    private func deleteMerged(
        _ facts: MergeFacts,
        caller: String,
        afterTurn: Bool = false,
        waiting: DeferredDelete? = nil
    ) async -> DeleteAfterMerge {
        let workspace = facts.workspace
        notice = nil
        let asker: MergeAsker = afterTurn ? .turnEnded(pane: caller) : .agent(caller: caller)
        // The Delete's notice is rewritten once it ends: only the last take is shown.
        let result = await holdingNotices {
            let result = await deleteAfterMerge(
                waiting?.way ?? .mergeCommit,
                facts: facts,
                asker: asker,
                merged: waiting?.merged ?? true
            )
            if case .deleted = result {
                if afterTurn, case .deleted(let title, let detail, let teardownFailed, let output, _)? = notice {
                    let plain = !teardownFailed && detail.isEmpty
                    notice =
                        plain
                        ? nil
                        : .deleted(
                            title: title,
                            detail: detail,
                            teardownFailed: teardownFailed,
                            output: output,
                            undo: nil
                        )
                } else if notice == nil, !afterTurn {
                    notice = .deleted(
                        title: "\(workspace.name) deleted",
                        detail: "",
                        teardownFailed: false,
                        output: nil,
                        undo: nil
                    )
                }
            }
            return result
        }
        await project?.refreshGit()
        if target != nil { reload() }
        return result
    }

    /// Deletes the workspace its agent merged with `delete` once that agent's turn ended, after the same
    /// checks as a Delete after a merge: what changed since keeps it, with a notice of why.
    ///
    /// A Stop that does not end the turn (a blocking Stop hook, a queued prompt) is followed by work
    /// within this long: the agent must stay idle for it before its workspace goes.
    static let turnSettle = Duration.seconds(1)

    /// Deletes the workspace its agent merged with `delete` once that agent's turn ended, after the same
    /// checks as a Delete after a merge: what changed since keeps it, with a notice of why.
    ///
    /// Besides them, the user's own new work keeps it: a tab opened in it since the merge, a program in
    /// front of a shell of its other tabs, a Review dialog about it, or the agent working again.
    ///
    /// - Parameter paneID: The pane whose turn ended (Stop).
    func runDeferredDelete(afterTurnOf paneID: String) async {
        guard let waiting = deferredDeletes.removeValue(forKey: paneID), let project else { return }
        let workspace = waiting.workspace
        guard isCurrent(workspace) else { return }
        guard let facts = waiting.facts else {
            await runDeferredGroupDelete(waiting, paneID: paneID)
            return
        }
        let key = PathKey.normalized(workspace.path)
        guard !isRunning, project.finishingByUser.insert(key).inserted else {
            _ = keepAfterTurn(workspace, "It is being merged or removed right now.", merged: waiting.merged)
            return
        }
        isRunning = true
        defer {
            isRunning = false
            project.finishingByUser.remove(key)
        }
        try? await Task.sleep(for: Self.turnSettle)
        // Re-check after the wait: the workspace may have gone, the agent may work again.
        guard isCurrent(workspace) else { return }
        if let reason = keepsAfterTurn(waiting, paneID: paneID) {
            _ = keepAfterTurn(workspace, reason, merged: waiting.merged)
            return
        }
        _ = await deleteMerged(facts, caller: paneID, afterTurn: true, waiting: waiting)
    }

    /// Why a workspace waiting for its agent's turn to end stays: what the user started since the merge.
    func keepsAfterTurn(_ waiting: DeferredDelete, paneID: String) -> String? {
        guard let project else { return nil }
        let workspace = waiting.workspace
        if let open = openDialogName(of: workspace) { return "It is open in Review's \(open) dialog." }
        if hasWorkingAgent(in: workspace, besides: nil) { return "An agent in it is working." }
        let tabs = project.tabs(for: workspace)
        if tabs.contains(where: { !waiting.tabs.contains($0.id) }) { return "A tab was opened in it after the merge." }
        let others = tabs.filter { tab in !tab.orderedPanes.contains { $0.agentID == paneID } }
        let foregrounds = center?.foregrounds?(others) ?? [:]
        let programs = others.compactMap { project.runningPrograms(in: $0, foregrounds: foregrounds) }
        guard !programs.isEmpty else { return nil }
        let names = programs.flatMap(\.names)
        return names.isEmpty ? "A program runs in it." : "A program runs in it: " + names.joined(separator: ", ") + "."
    }

    /// Keeps a workspace its agent merged with delete, with the notice "Merged; ws kept", or asked to
    /// delete alone, with "ws not deleted".
    @discardableResult
    func keepAfterTurn(_ workspace: WorkspaceModel, _ reason: String, merged: Bool) -> DeleteAfterMerge {
        notice = .failure(title: Self.keptTitle(workspace.name, merged: merged), detail: reason)
        return .kept(reason)
    }

    /// Forgets the deletion waiting for the turn of `paneID` to end: the turn ended otherwise (a new
    /// prompt after Esc, the session or the pane ended, Restart, or in error because a workspace the agent
    /// created failed), and a later Stop is another turn's.
    ///
    /// The workspace stays merged; a notice says so unless its tab went too.
    ///
    /// - Parameters:
    ///   - paneID: The agent's pane.
    ///   - tells: Shows "Merged; ws kept" with why.
    func dropDeferredDelete(of paneID: String, tells: Bool = true) {
        guard let waiting = deferredDeletes.removeValue(forKey: paneID), tells, isCurrent(waiting.workspace)
        else { return }
        notice = .failure(
            title: Self.keptTitle(waiting.workspace.name, merged: waiting.merged),
            detail: "Its \(AgentKind.defaultAgent.name)'s turn ended without finishing. Delete it from Review."
        )
    }

    /// Lists the agent files a carry into the target left open, and gives those both sides changed in
    /// the same lines the target's lines between conflict markers.
    private func markOpenConflicts(of workspace: WorkspaceModel, into report: inout AgentMerge) async {
        let open = workspace.agentFileConflicts.filter { $0.direction == .toBase }
        guard !open.isEmpty else { return }
        report.notCarried = open
        report.markers =
            await joinIntoWorkspace(open.filter { $0.reason == .bothChanged }.map(\.path), of: workspace) ?? []
    }

    /// Brings the target's lines of the text files among `paths` into the workspace between conflict
    /// markers, as Update project does.
    ///
    /// - Returns: The files that got them; `nil` when the join did not run, with the project's notice of
    ///   why when it failed.
    func joinIntoWorkspace(_ paths: [String], of workspace: WorkspaceModel) async -> [String]? {
        guard let project else { return nil }
        let joinable = await project.joinableAgentFiles(paths, of: workspace)
        guard let open = await project.joinAgentFilesIntoCopy(joinable, of: workspace) else { return nil }
        let left = Set(open.map(\.path))
        return joinable.filter { !left.contains($0) }
    }
}
