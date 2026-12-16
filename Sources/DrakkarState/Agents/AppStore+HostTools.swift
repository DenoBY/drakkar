import DrakkarModel
import DrakkarProtocol
import Foundation

// Drakkar's tools this Mac's host answers for the agents of the window's projects (`agent.tool`), as a server's host
// answers its agents with no Mac: the window asks it once the host knows where every pane is, and tells the user
// what the agent changed.
extension AppStore {
    /// Asks this Mac's host to run `tool` for the agent of the pane `agentID`, after the host learned where every pane
    /// is now and what the window runs in its workspaces: it knows the caller only by where it placed its pane.
    ///
    /// - Parameters:
    ///   - tool: The tool.
    ///   - arguments: Its arguments as the agent sent them.
    ///   - agentID: The pane of the agent.
    ///   - automation: What the window knows of an automation tool's call that the host does not.
    ///   - settings: What the window knows of a `workspace_settings` call that the host does not.
    ///   - flow: What the window knows of a flow tool's call that the host does not.
    ///   - backlog: What the window knows of a backlog tool's call by the agent of its Scratch.
    ///   - workspaceInfo: What the window knows of a `workspace_info` call that the host does not.
    ///   - rows: What the window shows of the workspaces of the caller's project, for `list_workspaces`,
    ///     `workspace_status`, `add_workspace_project`, `run_workspace_setup`, `try_workspace_setup`,
    ///     `create_workspaces` and `delete_workspace`, and with the report of what it applied.
    ///   - creation: What the window knows of a `create_workspaces` call that the host does not.
    ///   - applied: What came of what the host's answer to the same call had the window apply.
    ///   - change: What the window knows of the Merge or Delete a `merge_workspace` or `delete_workspace` call asks
    ///     for.
    /// - Returns: The host's answer, or why there is none: `outcomeUnknown` when it may have run.
    func runInHost(
        _ tool: String,
        arguments: [String: JSONValue],
        agentID: String,
        automation: AutomationToolFacts? = nil,
        settings: SettingsToolFacts? = nil,
        flow: FlowToolFacts? = nil,
        backlog: BacklogToolFacts? = nil,
        workspaceInfo: WorkspaceInfoFacts? = nil,
        rows: WorkspaceRowsFacts? = nil,
        creation: CreationToolFacts? = nil,
        applied: WorkspaceToolApplied? = nil,
        change: WorkspaceChangeFacts? = nil
    ) async -> Result<AgentToolAnswer, HostError> {
        placeAgents()
        agentPlacements.tell(running: workspacesRunning())
        let params = AgentToolParams(
            agentID: agentID,
            tool: tool,
            arguments: arguments,
            automation: automation,
            settings: settings,
            flow: flow,
            backlog: backlog,
            workspaceInfo: workspaceInfo,
            rows: rows,
            creation: creation,
            applied: applied,
            change: change
        )
        do {
            return .success(try await agentPlacements.tool(params))
        } catch let error as HostError {
            return .failure(error)
        } catch {
            // The window's calls ended: the call never went out.
            return .failure(.cancelled)
        }
    }

    /// Tells this Mac's host what came of what its answer to `tool` had the window apply, and returns the answer the
    /// host words for the agent of the pane `agentID`: a lost answer is asked for once more under the same id, which
    /// the host answers as the first.
    func reportApplied(
        _ applied: WorkspaceToolApplied,
        of tool: String,
        arguments: [String: JSONValue],
        agentID: String,
        check: String
    ) async -> MCPToolResult {
        switch await reportAppliedAnswer(applied, of: tool, arguments: arguments, agentID: agentID) {
        case .success(let answer): answer.result
        case .failure(let lost): .error(Self.hostToolFailure(tool, lost, check: check))
        }
    }

    /// Tells this Mac's host what came of what its answer to `tool` had the window apply, with what the window shows
    /// of the caller's project by then, `rows`, and returns the host's answer, or why there is none: a lost answer is
    /// asked for once more under the same id.
    func reportAppliedAnswer(
        _ applied: WorkspaceToolApplied,
        of tool: String,
        arguments: [String: JSONValue],
        agentID: String,
        rows: WorkspaceRowsFacts? = nil
    ) async -> Result<AgentToolAnswer, HostError> {
        var lost = HostError.internal
        for _ in 0..<2 {
            switch await runInHost(tool, arguments: arguments, agentID: agentID, rows: rows, applied: applied) {
            case .success(let answer): return .success(answer)
            case .failure(let error): lost = error
            }
        }
        return .failure(lost)
    }

    /// What the window runs in each workspace of this Mac's projects, and in each project's worktree of their
    /// workspaces of several repositories, by normalized path: from before this Mac's host hears of a run until the
    /// window saw it end, and the creations and removals the window shows.
    func workspacesRunning() -> [String: WorkspaceRunning] {
        var running: [String: WorkspaceRunning] = [:]
        for store in allStores where store.services.server == nil {
            for workspace in store.workspaces {
                let key = PathKey.normalized(workspace.path)
                if store.runsFullSetup(at: workspace.path) {
                    running[key] = .fullSetup
                } else if store.runsCommand(at: workspace.path), running[key] == nil {
                    running[key] = .command
                }
            }
            for member in store.workspaceGroups.flatMap(\.members) {
                guard let owner = store.projectStore(at: member.project), owner.runsCommand(at: member.worktree) else {
                    continue
                }
                let key = PathKey.normalized(member.worktree)
                if running[key] == nil { running[key] = .command }
            }
        }
        return running
    }

    /// What the window shows of the main checkout, the workspaces and the other worktrees of `project`, in the order of
    /// its sidebar, then of the worktrees of the projects of its folder, and of the workspaces it is still creating
    /// there: the rows' notes, the agents of their tabs, their setup strips and questions, whether they are being made or
    /// deleted, Review's merged marks, and the names and branches it holds for workspaces about to be created.
    func workspaceRowsFacts(of project: ProjectStore) -> WorkspaceRowsFacts {
        let shown = ([project.main] + project.copies).map { (project, $0) }
        let members = project.members.flatMap { member in member.workspaces.map { (member, $0) } }
        let rows = (shown + members).map { project, workspace in
            let tabs = project.tabs(for: workspace)
            let panes = tabs.flatMap(\.orderedPanes).filter { $0.kind.isAgent }
            var setupError: String?
            if case .failed(let failure) = project.setupStatus(at: workspace.path) {
                setupError = WorkspaceToolFacts.lastLines(of: failure.output)
            }
            return WorkspaceRowsFacts.Row(
                path: PathKey.normalized(workspace.path),
                note: project.note(for: workspace),
                // An agent that exited with code 0 shows an idle dot, yet nothing runs.
                agent: panes.contains { $0.exit == nil } ? AgentStatus.rollup(panes.map(\.displayStatus)) : nil,
                agentDetail: tabs.compactMap(\.statusPane).compactMap(\.activity).first,
                setup: Self.shownSetup(of: workspace, in: project),
                setupError: setupError,
                fullSetup: Self.shownFullSetup(of: workspace, in: project),
                merged: workspace.isMerged,
                busy: Self.busy(workspace, in: project)
            )
        }
        let creating = project.creatingWorkspaces.map { pending in
            WorkspaceRowsFacts.Creating(
                name: ProjectStore.toolName(of: pending),
                createdBy: pending.createdBy,
                copiedFiles: pending.progress?.files
            )
        }
        return WorkspaceRowsFacts(
            rows: rows,
            creating: creating,
            reservedNames: ([project] + project.members).flatMap(\.reservedChildNames).sorted(),
            reservedBranches: project.reservedBranches.sorted()
        )
    }

    /// Whether the window still makes `workspace` or deletes it.
    private static func busy(_ workspace: WorkspaceModel, in project: ProjectStore) -> WorkspaceRowsFacts.Busy? {
        if project.isBeingCreated(workspace) { return .creating }
        if project.removingWorktrees.contains(PathKey.normalized(workspace.path)) { return .deleting }
        return nil
    }

    /// Where the setup of `workspace` stands as the window shows it: "Run this setup?", a running setup, its strip.
    private static func shownSetup(of workspace: WorkspaceModel, in project: ProjectStore) -> WorkspaceToolFacts.Setup {
        if project.waitsForApproval(workspace.path) { return .waitingForApproval }
        let key = PathKey.normalized(workspace.path)
        if project.runningSetups[key] != nil || project.groupSetups[key]?.phase == .running { return .running }
        switch project.setupStatus(at: workspace.path) {
        case .failed(let failure): return failure.isRunning ? .running : .failed
        case .stopped(let failure): return failure.isRunning ? .running : .stopped
        case .skipped(let setup): return setup.isRunning ? .running : .skipped
        case .setupReady: return .notRun
        // The full setup's own state is `full_setup`.
        case .fullSetupFailed, .fullSetupStopped, .sharedDatabase, nil: return .ok
        }
    }

    /// The full setup of `workspace` while it runs or its strip shows it failed or stopped; `nil` otherwise.
    private static func shownFullSetup(of workspace: WorkspaceModel, in project: ProjectStore)
        -> WorkspaceToolFacts.FullSetup?
    {
        if project.runsFullSetup(at: workspace.path) { return .running }
        switch project.setupStatus(at: workspace.path) {
        case .fullSetupFailed(let failure): return failure.isRunning ? .running : .failed
        case .fullSetupStopped(let failure): return failure.isRunning ? .running : .stopped
        default: return nil
        }
    }

    /// What the agent reads when this Mac's host did not answer its tool: a lost answer is no refusal, as the tool may
    /// have run.
    ///
    /// - Parameters:
    ///   - tool: The tool.
    ///   - error: Why there is no answer.
    ///   - check: The tool that shows whether it ran.
    /// - Returns: One sentence for the agent.
    static func hostToolFailure(_ tool: String, _ error: HostError, check: String) -> String {
        guard error == .outcomeUnknown else {
            return "Drakkar's host did not run \(tool): \(ErrorText.of(error))"
        }
        return "Whether \(tool) went through is unknown: Drakkar's host did not say. Check it with \(check)."
    }
}
