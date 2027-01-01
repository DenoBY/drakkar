import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// `merge_workspace` and `delete_workspace`: the engine's own Merge and Delete, told by this Mac's window
// (`WorkspaceChangeFacts`) or, for a server's agent, from what the engine keeps (names, preferences, the branch as
// Settings say by default), with the checks an agent's Merge and Delete go by (`WorkspaceTools+Merge`,
// `WorkspaceTools+Delete`) and one wording (`AgentMerge`, `AgentDelete`, `GroupMergeResult`, `AgentGroupDelete`). A
// workspace of several repositories is merged and deleted as one.
extension WorkspaceTools {
    /// The Delete of `workspace` as the engine tells it with no client: its name, the project's preferences.
    func deleteRequest(
        of workspace: ToolWorkspace,
        in project: ToolProject,
        caller: String,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> WorkspaceDeleteRequest? {
        guard let layout = project.layout else { return nil }
        var told = Self.told(
            name: workspace.name,
            preferences: await engine.preferences.entry(for: project.root),
            by: engine.macSettings
        )
        // The setups the engine and its clients run count as the window's would: the Delete refuses, naming them.
        let running = engine.runningSetups()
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
    static func notLaidOut(_ project: ToolProject) -> String {
        "Drakkar has not read the workspaces of \(project.name) since its host started. Try again in a moment."
    }

    // MARK: - Merge

    /// `merge_workspace`: the engine's Merge of a workspace, of one repository or several, by merge commit, with Delete
    /// after it when asked; where the Merge dialog would ask, it refuses.
    ///
    /// For this Mac's window the Merge goes as the window tells it (``PaneToolFacts/change(_:rows:)``), and the answer carries
    /// what it did for the window to show.
    func mergeWorkspace(
        _ call: AgentToolCall,
        from caller: ToolWorkspace,
        in project: ToolProject,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> AgentToolAnswer {
        let (params, place, origin) = (call.params, call.place, call.origin)
        let agentID = params.agentID
        let workspace: ToolWorkspace
        switch WorkspaceToolAction.merge.target(of: params.arguments, from: caller, in: project.places) {
        case .success(let found): workspace = found
        case .failure(let refusal): return AgentToolAnswer(text: refusal.message, isError: true)
        }
        let change: WorkspaceChangeFacts? =
            if case .pane(.change(let facts, _)) = params.context { facts } else { nil }
        if origin != nil, change == nil {
            return AgentToolAnswer(text: AgentDelete.reviewNotReady, isError: true)
        }
        let title: String?
        switch ChildMergeMessage.title(from: params.arguments["title"]) {
        case .success(let read): title = read
        case .failure(let problem): return AgentToolAnswer(text: problem.message, isError: true)
        }
        let target = AgentMergeTarget(
            name: workspace.name,
            key: workspace.key,
            folder: workspace.path,
            group: workspace.group,
            isWorkspace: workspace.isWorkspace,
            createdBy: workspace.createdBy,
            cameBackFromTrash: workspace.entry?.marker?.cameBackFromTrash == true,
            into: project.parent(of: workspace).branch ?? ""
        )
        let deleteAfter = params.arguments["delete"]?.boolValue ?? false
        guard let origin, let facts = change else {
            let facts = await mergeFacts(of: workspace, in: project, caller: agentID, on: engine)
            // Re-check after await: the pane may have been forgotten, retired or moved meanwhile.
            guard engine.toolPlace(of: agentID) == place else {
                return AgentToolAnswer(text: DrakkarMCPTools.noPane(agentID), isError: true)
            }
            let ask = AgentMergeAsk(
                facts: facts,
                missing: Self.notLaidOut(project),
                agentID: agentID,
                origin: "",
                title: title,
                deleteAfter: deleteAfter
            )
            return await agentMerge(target, ask, on: engine)
        }
        let ask = AgentMergeAsk(
            facts: facts,
            missing: RemovalSnapshot.changedMeanwhile,
            agentID: agentID,
            origin: origin,
            title: title,
            deleteAfter: deleteAfter
        )
        return await agentMerge(target, ask, on: engine)
    }

    /// The Merge of `workspace` the agent `caller` asks for, as the engine tells it with no client.
    private func mergeFacts(
        of workspace: ToolWorkspace,
        in project: ToolProject,
        caller: String,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> WorkspaceChangeFacts {
        var facts = WorkspaceChangeFacts(workspace: workspace.key)
        if let group = workspace.group {
            let told = await engine.groupDeleteTold(of: group).group
            // A refusal names a folder a target is checked out in by its folder's name.
            let request = GroupMergeRequest(
                delete: GroupDeleteRequest(group: group.id, caller: caller, told: told),
                projects: told.rootProjects.map {
                    GroupMergeRequest.NamedProject(project: $0, name: $0.standardizedFileURL.lastPathComponent)
                }
            )
            facts.merge = WorkspaceChangeFacts.Merge(request: .group(request), delete: UUID())
        } else if workspace.isWorkspace,
            let delete = await deleteRequest(of: workspace, in: project, caller: caller, on: engine)
        {
            let parent = project.parent(of: workspace)
            let request = MergeRequest(
                project: delete.project,
                layout: delete.layout,
                workspace: delete.workspace,
                caller: caller,
                told: delete.told,
                names: Dictionary(([project.main] + project.workspaces).map { ($0.key, $0.name) }) { first, _ in first
                },
                parentName: parent.isMain ? nil : parent.name
            )
            facts.merge = WorkspaceChangeFacts.Merge(request: .workspace(request), delete: UUID())
        }
        return facts
    }

    // MARK: - Delete

    /// `delete_workspace`: the engine's Delete of a workspace, of one repository or several, as an agent asks for one:
    /// the caller's own once its turn ends, any other now; where the Delete dialog would ask, it refuses.
    ///
    /// For this Mac's window the Delete goes as the window tells it (``PaneToolFacts/change(_:rows:)``), and the answer
    /// carries what it did for the window to show.
    func deleteWorkspace(
        _ call: AgentToolCall,
        from caller: ToolWorkspace,
        in project: ToolProject,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> AgentToolAnswer {
        let (params, place, origin) = (call.params, call.place, call.origin)
        let agentID = params.agentID
        let workspace: ToolWorkspace
        switch WorkspaceToolAction.delete.target(of: params.arguments, from: caller, in: project.places) {
        case .success(let found): workspace = found
        case .failure(let refusal): return AgentToolAnswer(text: refusal.message, isError: true)
        }
        let target = AgentDeleteTarget(
            name: workspace.name,
            key: workspace.key,
            group: workspace.group,
            isWorkspace: workspace.isWorkspace
        )
        guard let origin else {
            let facts = await deleteFacts(of: workspace, in: project, caller: agentID, on: engine)
            // Re-check after await: the pane may have been forgotten, retired or moved meanwhile.
            guard engine.toolPlace(of: agentID) == place else {
                return AgentToolAnswer(text: DrakkarMCPTools.noPane(agentID), isError: true)
            }
            let ask = AgentDeleteAsk(
                facts: facts,
                rows: nil,
                missing: Self.notLaidOut(project),
                agentID: agentID,
                origin: ""
            )
            return await agentDelete(target, ask, on: engine)
        }
        guard case .pane(.change(let facts, let rows)) = params.context else {
            return AgentToolAnswer(text: AgentDelete.reviewNotReady, isError: true)
        }
        let ask = AgentDeleteAsk(
            facts: facts,
            rows: rows,
            missing: RemovalSnapshot.changedMeanwhile,
            agentID: agentID,
            origin: origin
        )
        return await agentDelete(target, ask, on: engine)
    }

    /// The Delete of `workspace` the agent `caller` asks for, as the engine tells it with no client.
    private func deleteFacts(
        of workspace: ToolWorkspace,
        in project: ToolProject,
        caller: String,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> WorkspaceChangeFacts {
        var facts = WorkspaceChangeFacts(workspace: workspace.key)
        if let group = workspace.group {
            let told = await engine.groupDeleteTold(of: group).group
            let request = GroupDeleteRequest(group: group.id, caller: caller, told: told)
            facts.delete = .group(GroupDeleteParams(request: request, id: UUID()))
        } else if workspace.isWorkspace,
            let request = await deleteRequest(of: workspace, in: project, caller: caller, on: engine)
        {
            facts.delete = .workspace(WorkspaceDeleteParams(request: request, id: UUID()))
        }
        return facts
    }

    /// What the engine's Delete of the workspace of several repositories named `name` did, for the agent's answer.
    static func report(of done: GroupDeleteDone, named name: String) -> AgentGroupDelete {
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
    func deleteTrialGroup(
        _ record: WorkspaceGroup,
        named name: String,
        agentID: String,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> String {
        var told = await engine.groupDeleteTold(of: record).group
        told.branchChoice = .ifMerged
        let request = GroupDeleteRequest(group: record.id, caller: agentID, told: told)
        let params = GroupDeleteParams(request: request, id: UUID())
        let done = await engine.groupDelete(params, origin: "")
        return Self.trialDeleted(done, named: name)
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
    static func groupStays(_ removal: GroupRemoval) -> String {
        if let reason = removal.parts.lazy.compactMap(\.result.stopReason).first { return reason }
        switch removal.folder {
        case .notUnlinked(let reason), .failed(let reason): return reason
        case .kept, .emptied, .root: return RemovalSnapshot.changedMeanwhile
        }
    }

    /// Deletes the trial workspace of `try_workspace_setup` as an agent's Delete of another workspace does; what came of
    /// it, for the answer.
    func deleteTrial(
        _ trial: ToolWorkspace,
        in project: ToolProject,
        agentID: String,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> String {
        guard var request = await deleteRequest(of: trial, in: project, caller: agentID, on: engine) else {
            let report = AgentDelete(outcome: .refused(Self.notLaidOut(project)), workspace: trial.name)
            return report.answer(undo: EngineTrash.undoWindow)
        }
        request.told.branchChoice = .ifMerged
        let params = WorkspaceDeleteParams(request: request, id: UUID())
        let done = await engine.deleteNow(params, origin: "")
        return Self.trialDeleted(done, named: trial.name)
    }

    /// What the Delete of the trial workspace `name` did, for the answer.
    static func trialDeleted(_ done: DeleteDone, named name: String) -> String {
        var report = AgentDelete(outcome: .refused(""), workspace: name)
        take(done, into: &report)
        let text = report.answer(undo: EngineTrash.undoWindow)
        guard case .deleted = report.outcome else { return text }
        return text + WorkspaceSettingsWords.trialTeardown
    }

    /// Words what the engine's Delete of another workspace did for the agent's answer.
    static func take(_ done: DeleteDone, into report: inout AgentDelete) {
        report.keptBranch = done.keptBranch
        report.note(done.stopped)
        switch done.outcome {
        case .kept(let refusal):
            report.outcome = .refused(refusal.reason + report.stoppedFirst)
        case .removed(let result, _):
            report.outcome = result.stopReason.map { .refused($0 + report.stoppedFirst) } ?? .deleted
        }
    }
}
