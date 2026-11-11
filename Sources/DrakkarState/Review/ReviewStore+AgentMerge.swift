import DrakkarModel
import DrakkarProtocol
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

    /// The pane of the agent the deletion is for, whose tab stays when its own workspace goes; `nil` for
    /// the dialog.
    var caller: String? {
        switch self {
        case .dialog: nil
        case .agent(let caller, _): caller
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
    /// True when this Mac's host did not say how the Delete asked for after the merge went.
    var deleteUnknown = false
}

/// Whether a Delete after a merge removed the workspace.
enum DeleteAfterMerge {
    case deleted
    /// Kept, for the reason given; `nil` when the workspace went meanwhile.
    case kept(String?)
    /// This Mac's host did not say how the Delete went: it may have run, and the end it tells later shows how.
    case unknown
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
        /// This Mac's host did not say whether the branch went in: it may have.
        case unknown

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
    /// True when this Mac's host did not say how the Delete asked for went: it may have run.
    var deleteUnknown = false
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
    /// deleted only once its turn ends, by this Mac's host (``deferInHost(_:caller:mergedInto:name:)``).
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
        // The host refuses a parent on a detached HEAD. The window's own dialogs are as they are now, while what it told
        // the host may be a moment old; its tabs know an agent typed into a shell, which the host's places do not yet.
        if let reason = occupiedRefusal(of: workspace, besides: caller) { return refuse(&report, reason) }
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

    /// Returns why an agent's merge or delete leaves `workspace` alone: open in a Review dialog, or agents other
    /// than `caller` busy there; `nil` when neither.
    func occupiedRefusal(of workspace: WorkspaceModel, besides caller: String?) -> String? {
        if let open = openDialogName(of: workspace) {
            return "\(workspace.name) is open in Review's \(open) dialog."
        }
        let busy = busyAgents(in: workspace, besides: caller)
        return busy.isEmpty ? nil : Self.busyRefusal(of: workspace, statuses: busy.map(\.displayStatus))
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
        AgentStatus.busyRefusal(of: workspace.name, statuses: statuses)
    }

    /// The Review dialog open about `workspace`, `Merge`, `Conflicts` or `Delete`; `nil` when none is.
    ///
    /// A merge under it would leave the dialog showing what is no longer so.
    func openDialogName(of workspace: WorkspaceModel) -> String? {
        openDialog.flatMap { $0.workspace === workspace ? $0.name : nil }
    }

    /// The workspace the open Review dialog is about, with the dialog's name; `nil` without one.
    var openDialog: (workspace: WorkspaceModel, name: String)? {
        dialog.flatMap(Self.subject)
    }

    /// The workspace `dialog` is about, with its name: `Merge`, `Conflicts`, `Delete`; `nil` for one about none.
    static func subject(of dialog: ReviewDialog) -> (workspace: WorkspaceModel, name: String)? {
        switch dialog {
        case .merge(let facts): (facts.workspace, "Merge")
        case .conflict(let facts): (facts.workspace, "Merge")
        case .conflicts(let facts): (facts.workspace, "Conflicts")
        case .delete(let facts): (facts.workspace, "Delete")
        case .groupMerge(let facts): (facts.workspace, "Merge")
        case .groupPullRequest(let facts): (facts.workspace, "Create pull requests")
        default: nil
        }
    }

    /// True when `caller` is the pane of an agent in `workspace`.
    func isOwn(_ workspace: WorkspaceModel, caller: String) -> Bool {
        project?.tabs(for: workspace).contains { $0.orderedPanes.contains { $0.agentID == caller } } ?? false
    }

    /// Asks this Mac's host to merge the workspace once it is claimed for the merge, and tells what followed.
    ///
    /// The host reads it, refuses what the Merge dialog would ask about, merges, carries its synced files and runs the
    /// Delete after it. The caller's own workspace goes after its turn: deleting it now would end the call, so the host
    /// checks that Delete now and keeps it for then.
    private func mergeClaimed(
        _ workspace: WorkspaceModel,
        deleteAfter: Bool,
        title: String?,
        caller: String,
        report: AgentMerge
    ) async -> AgentMerge {
        var report = report
        guard let project, let app = project.app else { return refuse(&report, "\(workspace.name) is gone.") }
        let own = deleteAfter && isOwn(workspace, caller: caller)
        let deletes = deleteAfter && !own
        let request: MergeRequest
        do {
            request = try await mergeRequest(of: workspace, caller: caller)
        } catch {
            return refuse(&report, ProjectStore.message(of: error))
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return refuse(&report, "\(workspace.name) is gone.") }
        let into = mergeTarget(of: workspace)
        // What the window knows at the ask of its own workspace's Delete: the tabs opened since are new work.
        let asked = DeferredInHost(
            workspace: workspace,
            tabs: own ? Set(project.tabs(for: workspace).map(\.id)) : [],
            target: into.branch,
            merged: true,
            mergedInto: into
        )
        let id = UUID()
        if deletes {
            askedInHost.insert(id)
            deletingInHost[id] = DeletingInHost(workspace: workspace, byUser: false, mergedInto: into)
        }
        let params = MergeParams(
            request: request,
            way: .mergeCommit,
            title: title,
            deleteAfter: deleteAfter,
            delete: id
        )
        let done: MergeDone
        do {
            done = try await app.hostDeletes.merge(params, undo: app.trash.undo)
        } catch {
            // The host may keep its Delete for the end of the turn: its end tells how it went.
            if own, error == .outcomeUnknown { deferredInHost[caller] = asked }
            await lostMerge(of: workspace, error, delete: deletes ? id : nil)
            report.outcome = error == .outcomeUnknown ? .unknown : .refused(ProjectStore.message(of: error))
            return report
        }
        if deletes, !done.outcome.wentIn {
            askedInHost.remove(id)
            deletingInHost[id] = nil
        }
        if let facts = done.facts { report.target = facts.into.branch }
        let asker = MergeAsker.agent(caller: caller, deletesAfterTurn: own)
        report = await take(done, of: workspace, delete: deletes ? id : nil, asker: asker, report: report)
        if own {
            var asked = asked
            if let facts = done.facts { (asked.target, asked.mergedInto) = (facts.into.branch, facts.into) }
            takeDeferred(done, asked: asked, caller: caller, report: &report)
        }
        // An agent's workspace goes once merged and idle (``ProjectStore/scheduleMergeChecks(after:)``).
        report.deletesByItself =
            !deleteAfter && workspace.createdBy == .agent && report.outcome.isMerged && !report.deleted
            && !workspace.cameBackFromTrash
        return report
    }

    /// Tells what the host's merge for an agent did: in notices, as after a Merge in Review, and in the answer;
    /// `delete` names the Delete after it, `nil` when none was asked of the host.
    private func take(
        _ done: MergeDone,
        of workspace: WorkspaceModel,
        delete: UUID?,
        asker: MergeAsker,
        report: AgentMerge
    ) async -> AgentMerge {
        var report = report
        switch done.outcome {
        case .stopped(let stop):
            let reason = stop.git.map(ProjectStore.message(of:)) ?? stop.reason
            guard stop.rightBeforeGit else { return refuse(&report, reason) }
            // The merge's own checks said why: nothing merged.
            notice = .failure(title: "Nothing merged", detail: reason)
            report.outcome = .refused(reason)
        case .failed(let failure):
            let detail = failure.git.map(ProjectStore.message(of:)) ?? failure.reason
            notice = .failure(title: "Merge failed", detail: detail)
            await project?.refreshGit()
            report.outcome = .refused(detail)
        case .syncedChanged:
            // An agent's merge writes no choices.
            report.outcome = .refused("\(workspace.name) changed while the merge started. Try again.")
        case .notCarried(let reason):
            project?.notice = .failure(title: "Synced files of \(workspace.name) not carried", detail: reason)
            report.outcome = .refused("Its synced files were not carried: \(reason)")
        case .conflicted(let files, let withUncommitted, let markers, _):
            report.outcome = .conflict(files, withUncommittedChanges: withUncommitted)
            report.markers = marked(markers, of: workspace)
            notice = .failure(
                title: "Not merged: \(workspace.name) can’t merge cleanly into \(report.target)",
                detail: "Conflicts: " + files.map(\.label).joined(separator: ", ") + "."
            )
        case .merged(let went):
            guard let read = done.facts else { break }
            let facts = MergeFacts(read: windowSpelling(read), of: workspace, unsentNotes: 0)
            let merged = await finishMerged(
                facts,
                went,
                deleteAfter: delete != nil,
                delete: delete ?? UUID(),
                asker: asker
            )
            report.outcome = .merged(commits: facts.commits.count, files: facts.fileCount)
            report.carried = merged.agentFiles
            report.deleted = merged.deleted
            report.kept = merged.kept
            report.deleteUnknown = merged.deleteUnknown
            report.stash = merged.stash
            if !merged.deleted { openConflicts(of: workspace, markers: went.markers, into: &report) }
        case .alreadyMerged(let went):
            report = await carried(went, of: workspace, delete: delete, facts: done.facts, report: report)
        }
        return report
    }

    /// Tells what the host did for an agent's merge of a workspace merged already: the synced files it carried, then
    /// the Delete after it, which `delete` names.
    private func carried(
        _ went: MergeWent,
        of workspace: WorkspaceModel,
        delete: UUID?,
        facts read: MergeDialogFacts?,
        report: AgentMerge
    ) async -> AgentMerge {
        var report = report
        report.outcome = .alreadyMerged
        if let carried = went.carried { report.carried = showMergeCarry(carried, of: workspace, byUser: true) }
        openConflicts(of: workspace, markers: went.markers, into: &report)
        guard let delete, let read else { return report }
        let facts = MergeFacts(read: windowSpelling(read), of: workspace, unsentNotes: 0)
        notice = nil
        // The Delete's notice is rewritten once it ends: only the last take is shown.
        let result = await holdingNotices {
            let result = await takeDelete(went.deleted, delete: delete, of: facts)
            if case .deleted = result, notice == nil {
                notice = .deleted(
                    title: "\(workspace.name) deleted",
                    detail: "",
                    teardownFailed: false,
                    output: nil,
                    undo: nil
                )
            }
            return result
        }
        await project?.refreshGit()
        if target != nil { reload() }
        switch result {
        case .deleted: report.deleted = true
        case .kept(let reason): report.kept = reason
        case .unknown: report.deleteUnknown = true
        }
        return report
    }

    /// Tells what this Mac's host did of the Delete after the merge of the caller's own workspace.
    ///
    /// The host checked it as it merged and keeps it for the end of the turn: the window keeps what it knew at the ask
    /// (`asked`) for that end, whatever it shows. A refusal is not told when the merge left synced files open, which the
    /// answer tells.
    private func takeDeferred(_ done: MergeDone, asked: DeferredInHost, caller: String, report: inout AgentMerge) {
        let went: MergeWent?
        switch done.outcome {
        case .merged(let merged), .alreadyMerged(let merged): went = merged
        default: went = nil
        }
        switch went?.deferred {
        case .deferred?:
            deferredInHost[caller] = asked
            report.deletesAfterTurn = true
        case .refused(let refusal)?:
            // Re-check after await: the workspace may have gone meanwhile.
            guard report.notCarried.isEmpty, isCurrent(asked.workspace) else { return }
            showKept(asked.workspace.name, refusal, merged: true)
            report.kept = refusal.reason
        case nil:
            break
        }
    }

    /// Refuses the merge with a notice of why.
    private func refuse(_ report: inout AgentMerge, _ reason: String) -> AgentMerge {
        notice = .failure(title: "\(report.workspace) not merged", detail: reason)
        report.outcome = .refused(reason)
        return report
    }

    /// Lists the synced files a carry into the target left open, and those that got the target's lines between
    /// conflict markers.
    private func openConflicts(of workspace: WorkspaceModel, markers: MarkedAgentFiles, into report: inout AgentMerge) {
        let open = workspace.agentFileConflicts.filter { $0.direction == .toBase }
        guard !open.isEmpty else { return }
        report.notCarried = open
        report.markers = marked(markers, of: workspace)
    }

    /// The synced files the host wrote conflict markers into; when the write failed, the project's notice says why.
    private func marked(_ markers: MarkedAgentFiles, of workspace: WorkspaceModel) -> [String] {
        if let failure = markers.failure {
            project?.notice = .failure(title: "Synced files of \(workspace.name) not updated", detail: failure)
        }
        return markers.paths
    }

    /// Why a workspace waiting for its agent's turn to end stays: what the user started since the ask, when its tabs
    /// were `asked`.
    ///
    /// - Parameters:
    ///   - workspace: The workspace that goes.
    ///   - asked: Its tabs at the ask: one opened since is the user's new work.
    ///   - paneID: The pane whose turn ended (Stop).
    /// - Returns: One sentence; `nil` when the workspace may go.
    func keepsAfterTurn(_ workspace: WorkspaceModel, tabs asked: Set<UUID>, paneID: String) -> String? {
        guard let project else { return nil }
        if let open = openDialogName(of: workspace) { return "It is open in Review's \(open) dialog." }
        if hasWorkingAgent(in: workspace, besides: nil) { return "An agent in it is working." }
        let tabs = project.tabs(for: workspace)
        if tabs.contains(where: { !asked.contains($0.id) }) { return "A tab was opened in it after the merge." }
        let others = tabs.filter { tab in !tab.orderedPanes.contains { $0.agentID == paneID } }
        let foregrounds = center?.foregrounds?(others) ?? [:]
        let programs = others.compactMap { project.runningPrograms(in: $0, foregrounds: foregrounds) }
        guard !programs.isEmpty else { return nil }
        let names = programs.flatMap(\.names)
        return names.isEmpty ? "A program runs in it." : "A program runs in it: " + names.joined(separator: ", ") + "."
    }

    /// Forgets the deletion this Mac's host keeps for the end of the turn of `paneID` once its pane closed: the host
    /// drops it without a word.
    ///
    /// Its process ended or started again, the host drops it and tells how it ended: what the window knew at the ask
    /// stays for that end.
    func forgetDeferredDelete(of paneID: String) {
        // One whose tabs retired for it waits for its end.
        guard deferredInHost[paneID]?.retired == nil else { return }
        deferredInHost[paneID] = nil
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
