import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension WorkspaceSettingsToolBroker {
    /// `run_workspace_setup`, which this Mac's host answers: the window starts the setup the host decided on, on the
    /// workspace's row as Run again and Run full setup do, waits for it as long as the host says, and has the host word
    /// how it went.
    ///
    /// Every start marks the workspace running before any await (``ProjectStore/startSetupAgain(in:)``,
    /// ``ProjectStore/runGroupSetup(at:projects:)``): a second call or a Delete alongside is refused. A lost answer
    /// of the host before the start starts nothing; a lost report is sent once more under the same id, which the host
    /// answers as the first.
    func runSetup(_ arguments: [String: JSONValue], for caller: Caller, agentID: String, app: AppStore) async
        -> MCPToolResult
    {
        let tool = WorkspaceSettingsMCPTools.runWorkspaceSetup
        let check = WorkspaceSettingsMCPTools.workspaceSettings
        if let refusal = Self.unlisted(caller, cannot: "run a workspace's setup") { return .error(refusal.message) }
        let place = caller.place
        await app.services.preferences?.flush()
        for store in [place] + place.members { await store.services.workspaceRuns.saved() }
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
        guard case .runSetup(let run)? = answer.apply else { return answer.result }
        // Re-check after await: an agent that is gone is answered by no one.
        guard app.place(ofAgent: agentID)?.project === place else { return AgentWorkspaceBroker.noPane(agentID) }
        let outcome = await apply(run, in: place)
        await app.services.preferences?.flush()
        return await app.reportApplied(
            WorkspaceToolApplied(id: run.id, outcome: outcome),
            of: tool,
            arguments: arguments,
            agentID: agentID,
            check: check
        )
    }

    /// Starts the setups `run` names in the workspace of `place` it names, and waits for them at most as long as it
    /// says.
    private func apply(_ run: WorkspaceToolApply.RunSetup, in place: ProjectStore) async
        -> WorkspaceToolApplied.Outcome
    {
        guard let workspace = place.workspaces.first(where: { PathKey.normalized($0.path) == run.workspace }) else {
            return .setupRan(nil)
        }
        // Checked with the start, in one turn: another call may have started a setup there since the host decided.
        if place.runsFullSetup(at: workspace.path) { return .alreadyRunning(full: true) }
        if place.runsCommand(at: workspace.path) { return .alreadyRunning(full: false) }
        guard let names = run.projects else {
            let started =
                run.full ? place.startFullSetup(in: workspace.path) : place.startSetupAgain(in: workspace.path)
            switch await wait(for: started, within: run.wait) {
            case .ended(let ran): return .setupRan(ran)
            case .stillRunning: return .stillRuns
            }
        }
        return await applyGroup(run, projects: names, in: workspace, of: place)
    }

    /// Starts the setups of the projects `names` of the workspace of several repositories `workspace`, and waits for
    /// them at most as long as `run` says.
    private func applyGroup(
        _ run: WorkspaceToolApply.RunSetup,
        projects names: [String],
        in workspace: WorkspaceModel,
        of place: ProjectStore
    ) async -> WorkspaceToolApplied.Outcome {
        guard let group = place.workspaceGroup(of: workspace) else { return .setupRan(nil) }
        let targets = names.compactMap { name -> GroupSetupTarget? in
            guard let root = place.repository.projects.first(where: { $0.name == name }),
                let store = place.projectStore(at: root.path), let member = group.member(of: root.path)
            else { return nil }
            return GroupSetupTarget(name: name, store: store, worktree: member.worktree)
        }
        guard !targets.isEmpty else { return .setupRan(nil) }
        let started =
            run.full
            ? place.runGroupFullSetup(at: workspace.path, projects: targets)
            : place.runGroupSetup(at: workspace.path, projects: targets)
        guard let started else { return .alreadyRunning(full: false) }
        switch await wait(for: started, within: run.wait) {
        case .ended(let runs):
            return .groupRan(runs.map { WorkspaceToolApplied.ProjectRun(project: $0.project, run: $0.run) })
        case .stillRunning:
            return .stillRuns
        }
    }

    /// Why an agent cannot use a workspace, in one sentence.
    struct Refusal: Error {
        let message: String
    }

    /// Why `caller` may not do `action`, such as `run a workspace's setup`, to workspaces' setups.
    ///
    /// It runs in an agent's copy or another worktree, not in the main checkout or a listed workspace;
    /// `nil` when it may.
    static func unlisted(_ caller: Caller, cannot action: String) -> Refusal? {
        let project = caller.place
        let own = project.workspace(of: caller.tab)
        // `workspace(of:)` falls back to main for a tab in no listed workspace: such a caller is neither.
        let ownKey = PathKey.normalized(caller.tab.workspacePath)
        let isListed =
            own.isMain
            ? ownKey == PathKey.normalized(project.main.path)
            : project.workspaces.contains { $0 === own } && ownKey == PathKey.normalized(own.path)
        guard !isListed else { return nil }
        return Refusal(
            message: WorkspaceSettingsWords.unlisted(caller.tab.workspacePath, of: project.project.name, cannot: action)
        )
    }

    /// How waiting for a setup ended.
    enum SetupWait<Value: Sendable> {
        /// The setup ended with this value.
        case ended(Value)
        case stillRunning
    }

    /// Waits for `setup`, started before the first await so the workspace counts as running from the
    /// check on, at most `limit`; the setup goes on after that, as Run again's would.
    func wait<Value: Sendable>(for setup: Task<Value, Never>, within limit: Duration) async -> SetupWait<Value> {
        let waiter = OnceWaiter<SetupWait<Value>>()
        return await withCheckedContinuation { continuation in
            waiter.continuation = continuation
            let timer = Task {
                try? await Task.sleep(for: limit)
                waiter.resume(.stillRunning)
            }
            Task {
                let value = await setup.value
                timer.cancel()
                waiter.resume(.ended(value))
            }
        }
    }
}

/// A continuation resumed once, by whichever of its resumers comes first.
@MainActor
private final class OnceWaiter<Value: Sendable> {
    var continuation: CheckedContinuation<Value, Never>?

    func resume(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
