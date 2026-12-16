import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// `merge_workspace` and `delete_workspace` of a server's agent: the engine's own Merge and Delete, told from what the
// engine keeps (names, preferences, the branch as Settings say by default), with the checks an agent's Merge and Delete
// go by, and the answers in the words of the Mac's window (`AgentMerge`, `AgentDelete`, `GroupMergeResult`,
// `AgentGroupDelete`). A workspace of several repositories is merged and deleted as one.
extension HostEngine {
    /// The Delete of `workspace` as the engine tells it with no client: its name, the project's preferences.
    private func deleteRequest(of workspace: ToolWorkspace, in project: ToolProject, caller: String) async
        -> WorkspaceDeleteRequest?
    {
        guard let layout = project.layout else { return nil }
        var told = Self.told(name: workspace.name, preferences: await preferences.entry(for: project.root))
        // The setups the engine and its clients run count as the window's would: the Delete refuses, naming them.
        let running = runningSetups()
        told.runningSetups = running.mapValues(\.command)
        told.runningFullSetups = running.filter(\.value.isFull).map(\.key)
        return WorkspaceDeleteRequest(
            project: project.root,
            layout: layout,
            workspace: workspace.path,
            caller: caller,
            told: told
        )
    }

    /// Why a workspace the engine cannot place in its project's layout stays.
    private static func notLaidOut(_ project: ToolProject) -> String {
        "Drakkar has not read the workspaces of \(project.name) since its host started. Try again in a moment."
    }

    // MARK: - Merge

    /// `merge_workspace`: the engine's Merge of a workspace of one repository by merge commit, with Delete after it when
    /// asked; where the Merge dialog would ask, it refuses.
    func mergeWorkspace(
        _ arguments: [String: JSONValue],
        from caller: ToolWorkspace,
        in project: ToolProject,
        at place: AgentWorkspace,
        agentID: String
    ) async -> AgentToolAnswer {
        let workspace: ToolWorkspace
        switch WorkspaceToolAction.merge.target(of: arguments, from: caller, in: project.places) {
        case .success(let found): workspace = found
        case .failure(let refusal): return AgentToolAnswer(text: refusal.message, isError: true)
        }
        let title: String?
        switch ChildMergeMessage.title(from: arguments["title"]) {
        case .success(let read): title = read
        case .failure(let problem): return AgentToolAnswer(text: problem.message, isError: true)
        }
        let deleteAfter = arguments["delete"]?.boolValue ?? false
        let parent = project.parent(of: workspace)
        var report = AgentMerge(
            outcome: .refused(""),
            workspace: workspace.name,
            target: parent.branch ?? "",
            folder: workspace.path
        )
        if let group = workspace.group {
            return await mergeGroup(
                workspace,
                record: group,
                title: title,
                deleteAfter: deleteAfter,
                at: place,
                agentID: agentID
            )
        }
        // As the window's: an agent's copy or another worktree that is no workspace has nothing to merge.
        guard workspace.entry?.kind.isWorkspace == true else {
            report.outcome = .refused(AgentMerge.notWorkspace(workspace.name))
            return Self.answer(report)
        }
        guard let delete = await deleteRequest(of: workspace, in: project, caller: agentID) else {
            report.outcome = .refused(Self.notLaidOut(project))
            return Self.answer(report)
        }
        // Re-check after await: the pane may have been forgotten, retired or moved meanwhile.
        guard toolPlace(of: agentID) == place else {
            return AgentToolAnswer(text: Self.unknownPane(agentID), isError: true)
        }
        let request = MergeRequest(
            project: delete.project,
            layout: delete.layout,
            workspace: delete.workspace,
            caller: agentID,
            told: delete.told,
            names: Dictionary(([project.main] + project.workspaces).map { ($0.key, $0.name) }) { first, _ in first },
            parentName: parent.isMain ? nil : parent.name
        )
        let params = MergeParams(
            request: request,
            way: .mergeCommit,
            title: title,
            deleteAfter: deleteAfter,
            delete: UUID()
        )
        let done = await merge(params, origin: "")
        if let facts = done.facts { report.target = facts.into.branch }
        Self.take(done, into: &report)
        report.deletesByItself = AgentMerge.deletesByItself(
            deleteAsked: deleteAfter,
            createdBy: workspace.createdBy,
            merged: report.outcome.isMerged,
            deleted: report.deleted,
            cameBackFromTrash: workspace.entry?.marker?.cameBackFromTrash == true
        )
        return Self.answer(report)
    }

    /// `merge_workspace` of a workspace of several repositories: the engine's Merge of every project with commits into
    /// its own target by merge commits, all of them or none, with Delete after it when asked.
    private func mergeGroup(  // swiftlint:disable:this function_parameter_count
        _ workspace: ToolWorkspace,
        record: WorkspaceGroup,
        title: String?,
        deleteAfter: Bool,
        at place: AgentWorkspace,
        agentID: String
    ) async -> AgentToolAnswer {
        let told = await groupDeleteTold(of: record).group
        // A project's worktree that came back from the trash is not deleted by itself once merged, as on the Mac.
        var cameBack = false
        for member in record.members {
            let key = PathKey.normalized(member.worktree)
            let entries = await lists.current(of: member.project)?.entries ?? []
            cameBack =
                cameBack
                || entries.contains {
                    PathKey.normalized($0.worktree.path) == key && $0.marker?.cameBackFromTrash == true
                }
        }
        // Re-check after await: the pane may have been forgotten, retired or moved meanwhile.
        guard toolPlace(of: agentID) == place else {
            return AgentToolAnswer(text: Self.unknownPane(agentID), isError: true)
        }
        // A refusal names a folder a target is checked out in by its folder's name.
        let request = GroupMergeRequest(
            delete: GroupDeleteRequest(group: record.id, caller: agentID, told: told),
            projects: told.rootProjects.map {
                GroupMergeRequest.NamedProject(project: $0, name: $0.standardizedFileURL.lastPathComponent)
            }
        )
        let params = GroupMergeParams(
            request: request,
            way: .mergeCommit,
            title: title,
            deleteAfter: deleteAfter,
            delete: UUID()
        )
        let done = await groupMerge(params, origin: "")
        var result = GroupMergeResult(
            workspace: workspace.name,
            projects: done.projects,
            leftOut: done.leftOut,
            refusal: done.refusal
        )
        switch done.deleted?.outcome {
        case .deferred?: result.deletesAfterTurn = true
        case .kept(let refusal)?: result.kept = refusal.reason
        case .removed(let removal)?:
            if removal.group == nil { result.deleted = true } else { result.kept = Self.groupStays(removal) }
        case nil: break
        }
        result.deletesByItself = AgentMerge.deletesByItself(
            deleteAsked: deleteAfter,
            createdBy: workspace.createdBy,
            merged: result.isMerged,
            deleted: result.deleted,
            cameBackFromTrash: cameBack
        )
        return AgentToolAnswer(text: result.answer(undo: EngineTrash.undoWindow), isError: !result.isMerged)
    }

    /// Words what the engine's Merge did as the window's answer does.
    private static func take(_ done: MergeDone, into report: inout AgentMerge) {
        switch done.outcome {
        case .stopped(let stop):
            report.outcome = .refused(stop.sentence)
        case .failed(let failure):
            report.outcome = .refused(failure.sentence)
        case .syncedChanged:
            report.outcome = .refused(AgentMerge.changedMeanwhile(report.workspace))
        case .notCarried(let reason):
            report.outcome = .refused(AgentMerge.notCarried(reason))
        case .conflicted(let files, let withUncommitted, let markers, _):
            report.outcome = .conflict(files, withUncommittedChanges: withUncommitted)
            report.markers = markers.paths
        case .merged(let went):
            report.outcome = .merged(commits: done.facts?.commits.count ?? 0, files: done.facts?.fileCount ?? 0)
            take(went, into: &report)
        case .alreadyMerged(let went):
            report.outcome = .alreadyMerged
            take(went, into: &report)
        }
    }

    /// Words what followed a merge that went in, or of a workspace merged already: its synced files, the stash, the
    /// Delete after it.
    private static func take(_ went: MergeWent, into report: inout AgentMerge) {
        if let carry = went.carried?.carry, carry.direction == .toBase {
            report.carried = carry.carried.count
            report.notCarried = carry.conflicts
            if !carry.conflicts.isEmpty { report.markers = went.markers.paths }
        }
        report.stash = went.stash
        switch went.deferred {
        case .deferred?: report.deletesAfterTurn = true
        case .refused(let refusal)?: report.kept = refusal.reason
        case nil: break
        }
        switch went.deleted?.outcome {
        case .removed(let result, _)?:
            if let reason = result.stopReason {
                report.kept = reason
            } else {
                report.deleted = true
            }
        case .kept(let refusal)?: report.kept = refusal.reason
        case nil: break
        }
    }

    private static func answer(_ merge: AgentMerge) -> AgentToolAnswer {
        AgentToolAnswer(text: merge.answer(undo: EngineTrash.undoWindow), isError: merge.isError)
    }

    // MARK: - Delete

    /// `delete_workspace`: the engine's Delete of a workspace, of one repository or several, as an agent asks for one:
    /// the caller's own once its turn ends, any other now; where the Delete dialog would ask, it refuses.
    func deleteWorkspace(
        _ arguments: [String: JSONValue],
        from caller: ToolWorkspace,
        in project: ToolProject,
        at place: AgentWorkspace,
        agentID: String
    ) async -> AgentToolAnswer {
        let workspace: ToolWorkspace
        switch WorkspaceToolAction.delete.target(of: arguments, from: caller, in: project.places) {
        case .success(let found): workspace = found
        case .failure(let refusal): return AgentToolAnswer(text: refusal.message, isError: true)
        }
        if let group = workspace.group {
            return await deleteGroup(workspace, record: group, at: place, agentID: agentID)
        }
        var report = AgentDelete(outcome: .refused(""), workspace: workspace.name)
        guard workspace.entry?.kind.isWorkspace == true else {
            report.outcome = .refused(AgentDelete.notWorkspace(workspace.name))
            return Self.answer(report)
        }
        // As the window's: what runs there refuses before the Delete reads what it would stop.
        if let running = await runningNow().keepingDelete(of: workspace.key) {
            report.outcome = .refused(AgentDelete.refusal(of: workspace.name, while: running))
            return Self.answer(report)
        }
        guard let request = await deleteRequest(of: workspace, in: project, caller: agentID) else {
            report.outcome = .refused(Self.notLaidOut(project))
            return Self.answer(report)
        }
        // Re-check after await: the pane may have been forgotten, retired or moved meanwhile.
        guard toolPlace(of: agentID) == place else {
            return AgentToolAnswer(text: Self.unknownPane(agentID), isError: true)
        }
        // Deleting its own folder now would end the call: it goes once the caller's turn ends.
        if workspace.key == caller.key {
            switch await delete(request) {
            case .deferred(let keptBranch):
                report.outcome = .deletesAfterTurn
                report.keptBranch = keptBranch
            case .refused(let refusal):
                report.outcome = .refused(refusal.reason)
            }
            return Self.answer(report)
        }
        Self.take(await deleteNow(WorkspaceDeleteParams(request: request, id: UUID()), origin: ""), into: &report)
        return Self.answer(report)
    }

    /// `delete_workspace` of a workspace of several repositories: the engine's Delete as an agent asks for one, every
    /// project's worktree and then the folder; the caller's own once its turn ends, any other now.
    private func deleteGroup(
        _ workspace: ToolWorkspace,
        record: WorkspaceGroup,
        at place: AgentWorkspace,
        agentID: String
    ) async -> AgentToolAnswer {
        let told = await groupDeleteTold(of: record).group
        // Re-check after await: the pane may have been forgotten, retired or moved meanwhile.
        guard toolPlace(of: agentID) == place else {
            return AgentToolAnswer(text: Self.unknownPane(agentID), isError: true)
        }
        let report = await deleteGroup(record, named: workspace.name, told: told, agentID: agentID)
        return AgentToolAnswer(text: report.answer(undo: EngineTrash.undoWindow), isError: report.isError)
    }

    /// The engine's Delete of the workspace of several repositories `record`, named `name` in the tools, as the agent
    /// `agentID` asks for one; what came of it.
    private func deleteGroup(
        _ record: WorkspaceGroup,
        named name: String,
        told: GroupDeleteTold,
        agentID: String
    ) async -> AgentGroupDelete {
        let request = GroupDeleteRequest(group: record.id, caller: agentID, told: told)
        return Self.report(of: await groupDelete(GroupDeleteParams(request: request, id: UUID()), origin: ""), named: name)
    }

    /// What the engine's Delete of the workspace of several repositories named `name` did, for the agent's answer.
    private static func report(of done: GroupDeleteDone, named name: String) -> AgentGroupDelete {
        var report = AgentGroupDelete(outcome: .refused(""), workspace: name)
        report.keptBranch = done.keptBranch
        switch done.outcome {
        case .deferred:
            report.outcome = .deletesAfterTurn
        case .kept(let refusal):
            report.outcome = .refused(refusal.reason)
        case .removed(let removal):
            report.take(removal, stays: Self.groupStays(removal))
        }
        return report
    }

    /// Deletes the trial workspace of several repositories of `try_workspace_setup` as an agent's Delete of another
    /// workspace does; what came of it, for the answer.
    func deleteTrialGroup(_ record: WorkspaceGroup, named name: String, agentID: String) async -> String {
        let told = await groupDeleteTold(of: record).group
        let request = GroupDeleteRequest(group: record.id, caller: agentID, told: told)
        return Self.trialDeleted(await groupDelete(GroupDeleteParams(request: request, id: UUID()), origin: ""), named: name)
    }

    /// What the Delete of the trial workspace of several repositories `name` did, for the answer.
    static func trialDeleted(_ done: GroupDeleteDone, named name: String) -> String {
        let report = report(of: done, named: name)
        let text = report.answer(undo: EngineTrash.undoWindow)
        guard case .deleted = report.outcome else { return text }
        return text + WorkspaceSettingsWords.trialTeardown
    }

    /// Why a workspace of several repositories stays after its removal ran: the step that stopped a project's, in its
    /// own words, or why its folder stayed.
    private static func groupStays(_ removal: GroupRemoval) -> String {
        if let reason = removal.parts.lazy.compactMap(\.result.stopReason).first { return reason }
        switch removal.folder {
        case .notUnlinked(let reason), .failed(let reason): return reason
        case .kept, .emptied, .root: return RemovalSnapshot.changedMeanwhile
        }
    }

    /// Deletes the trial workspace of `try_workspace_setup` as an agent's Delete of another workspace does; what came of
    /// it, for the answer.
    func deleteTrial(_ trial: ToolWorkspace, in project: ToolProject, agentID: String) async -> String {
        guard let request = await deleteRequest(of: trial, in: project, caller: agentID) else {
            let report = AgentDelete(outcome: .refused(Self.notLaidOut(project)), workspace: trial.name)
            return report.answer(undo: EngineTrash.undoWindow)
        }
        return Self.trialDeleted(await deleteNow(WorkspaceDeleteParams(request: request, id: UUID()), origin: ""), named: trial.name)
    }

    /// What the Delete of the trial workspace `name` did, for the answer.
    static func trialDeleted(_ done: DeleteDone, named name: String) -> String {
        var report = AgentDelete(outcome: .refused(""), workspace: name)
        take(done, into: &report)
        let text = report.answer(undo: EngineTrash.undoWindow)
        guard case .deleted = report.outcome else { return text }
        return text + WorkspaceSettingsWords.trialTeardown
    }

    /// Words what the engine's Delete of another workspace did as the window's answer does.
    private static func take(_ done: DeleteDone, into report: inout AgentDelete) {
        report.keptBranch = done.keptBranch
        report.note(done.stopped)
        switch done.outcome {
        case .kept(let refusal):
            report.outcome = .refused(refusal.reason + report.stoppedFirst)
        case .removed(let result, _):
            report.outcome = result.stopReason.map { .refused($0 + report.stoppedFirst) } ?? .deleted
        }
    }

    private static func answer(_ deletion: AgentDelete) -> AgentToolAnswer {
        AgentToolAnswer(text: deletion.answer(undo: EngineTrash.undoWindow), isError: deletion.isError)
    }
}
