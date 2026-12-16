import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// The call a trial is reported under to this Mac's host.
private struct TrialReport {
    let trial: WorkspaceToolApply.CreateTrial
    let arguments: [String: JSONValue]
    let agentID: String
    /// The project the trial is made in: the folder's own in a folder of several repositories.
    let place: ProjectStore

    @MainActor
    func send(_ outcome: WorkspaceToolApplied.Outcome, app: AppStore) async -> Result<AgentToolAnswer, HostError> {
        await app.reportAppliedAnswer(
            WorkspaceToolApplied(id: trial.id, outcome: outcome),
            of: WorkspaceSettingsMCPTools.tryWorkspaceSetup,
            arguments: arguments,
            agentID: agentID
        )
    }
}

/// The host's answer to the report of a trial's Delete, once it came or was lost.
@MainActor
private final class TrialAnswer {
    var result: Result<AgentToolAnswer, HostError>?

    func take(_ result: Result<AgentToolAnswer, HostError>) throws(HostError) -> AgentToolAnswer {
        self.result = result
        return try result.get()
    }
}

extension WorkspaceSettingsToolBroker {
    /// `try_workspace_setup`, which this Mac's host answers: the window makes the trial workspace the host decided on
    /// as it makes the user's, with its row and Stop but no agent and no question, waits for it as long as the host
    /// says, and has the host delete it as an agent's Delete of another workspace, which the window shows as its own;
    /// the host words the answer.
    ///
    /// A trial that outlasts the wait goes on: the host answers that it still runs, and the window asks for its Delete
    /// once it is made, whether or not an agent waits. A lost answer of the host before the trial starts makes
    /// nothing; a lost report is sent once more under the same id.
    func trySetup(_ arguments: [String: JSONValue], for caller: Caller, agentID: String, app: AppStore) async
        -> MCPToolResult
    {
        let tool = WorkspaceSettingsMCPTools.tryWorkspaceSetup
        let check = WorkspaceSettingsMCPTools.workspaceSettings
        if let refusal = Self.unlisted(caller, cannot: "try a workspace's setup") { return .error(refusal.message) }
        let place = caller.place
        await app.services.preferences?.flush()
        // Re-check after await: the pane may have closed meanwhile, or moved to another workspace's tab.
        guard app.place(ofAgent: agentID)?.project === place else { return AgentWorkspaceBroker.noPane(agentID) }
        let asked = await app.runInHost(
            tool,
            arguments: arguments,
            agentID: agentID,
            settings: settingsFacts(of: place, app: app),
            rows: app.workspaceRowsFacts(of: place)
        )
        let answer: AgentToolAnswer
        switch asked {
        case .success(let got): answer = got
        case .failure(let error): return .error(AppStore.hostToolFailure(tool, error, check: check))
        }
        guard case .createTrial(let trial)? = answer.apply else { return answer.result }
        // The host holds the project's one trial until the window reports it: it is made even for an agent gone.
        let made = Task { await Self.make(trial, in: place) }
        let report = TrialReport(trial: trial, arguments: arguments, agentID: agentID, place: place)
        switch await wait(for: made, within: trial.wait) {
        case .ended(let workspace):
            return Self.result(await finish(report, workspace, app: app))
        case .stillRunning:
            let outlasted = await report.send(.stillRuns, app: app)
            Task { _ = await self.finish(report, await made.value, app: app) }
            return Self.result(outlasted)
        }
    }

    /// What the agent reads of the host's answer to a trial's report.
    private static func result(_ answer: Result<AgentToolAnswer, HostError>) -> MCPToolResult {
        switch answer {
        case .success(let answer): answer.result
        case .failure(let error):
            .error(
                AppStore.hostToolFailure(
                    WorkspaceSettingsMCPTools.tryWorkspaceSetup,
                    error,
                    check: WorkspaceSettingsMCPTools.workspaceSettings
                )
            )
        }
    }

    /// Makes the trial workspace `trial` names in `place`, as the user's workspaces are made, its setups run as part
    /// of it.
    private static func make(_ trial: WorkspaceToolApply.CreateTrial, in place: ProjectStore) async
        -> WorkspaceCreationResult
    {
        var request = NewWorkspaceRequest(branchType: trial.branchType, branchName: trial.name, agent: .shell)
        request.projects = trial.projects.map { GroupProject(projectRoot: $0) }
        request.setupTrial = true
        return trial.projects.isEmpty ? await place.createWorkspace(request) : await place.createGroupWorkspace(request)
    }

    /// Reports the trial made, with its Delete, or not made; the host's answer.
    private func finish(_ report: TrialReport, _ made: WorkspaceCreationResult, app: AppStore) async
        -> Result<AgentToolAnswer, HostError>
    {
        let workspace: WorkspaceModel
        switch made {
        case .success(let model): workspace = model
        case .failure(let failure): return await report.send(.trialFailed(failure.message), app: app)
        }
        let place = report.place
        for store in [place] + place.members { await store.services.workspaceRuns.saved() }
        await app.groupRecords.flush()
        return await deleteTrial(workspace, report, app: app)
    }

    /// Has this Mac's host delete the trial `workspace` as an agent's Delete of another workspace, which the window
    /// claims, checks and shows as its own: the notice, the trash with Undo; the host's answer.
    private func deleteTrial(_ workspace: WorkspaceModel, _ report: TrialReport, app: AppStore) async
        -> Result<AgentToolAnswer, HostError>
    {
        let place = report.place
        let made = { (delete: WorkspaceToolApplied.TrialDelete) in
            WorkspaceToolApplied.Outcome.trialMade(WorkspaceToolApplied.TrialMade(workspace: workspace.path, delete: delete))
        }
        guard let review = app.reviews?.store(for: place) ?? place.review else {
            let reason = WorkspaceSettingsWords.reviewNotReady(place.toolName(of: workspace))
            return await report.send(made(.kept(reason)), app: app)
        }
        let answered = TrialAnswer()
        let undo = HostWorkspaceDeletes.seconds(of: app.trash.undo)
        let refused: String?
        if place.workspaceGroup(of: workspace) != nil {
            let deletion = await review.deleteGroupForAgent(workspace, caller: report.agentID) { request, id throws(HostError) in
                let params = GroupDeleteParams(request: request, id: id, undoSeconds: undo)
                let answer = try answered.take(await report.send(made(.group(params)), app: app))
                guard case .groupDeleted(let done)? = answer.change else { throw .internal }
                return done
            }
            if case .refused(let reason) = deletion.outcome { refused = reason } else { refused = nil }
        } else {
            let deletion = await review.deleteForAgent(workspace, caller: report.agentID) { request, id throws(HostError) in
                let params = WorkspaceDeleteParams(request: request, id: id, undoSeconds: undo)
                let answer = try answered.take(await report.send(made(.workspace(params)), app: app))
                guard case .deleted(let done)? = answer.change else { throw .internal }
                return done
            }
            if case .refused(let reason) = deletion.outcome { refused = reason } else { refused = nil }
        }
        if let result = answered.result { return result }
        // Kept before the host was asked: the notice says why.
        return await report.send(made(.kept(refused ?? RemovalSnapshot.changedMeanwhile)), app: app)
    }
}
