import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// Answers Drakkar's MCP tools for the agents in Drakkar's panes.
///
/// The caller is only ever the pane named by `X-Drakkar-Agent`, found with `AppStore.place(ofAgent:)`;
/// an unknown pane gets an error result. `create_workspaces` goes through
/// ``ProjectStore/newChildWorkspaces(parent:requests:)``; `merge_workspace` runs Review's Merge
/// (``ReviewStore/mergeForAgent(_:deleteAfter:title:caller:)``) and `delete_workspace` its Delete
/// (``ReviewStore/deleteForAgent(_:caller:)``); `workspace_info`, `list_workspaces`, `workspace_status` and
/// `add_workspace_project` this Mac's host answers (`agent.tool`), told what only the window knows
/// (`WorkspaceInfoFacts`, `WorkspaceRowsFacts`), and the window adds the project the host decides on. No tool
/// pushes, and none merges or deletes but those two, which the user asks for (SEC-5). In a folder of several
/// repositories the workspaces are of several (``WorkspaceGroup``): `create_workspaces` takes each task's
/// projects, `add_workspace_project` adds one, and `merge_workspace` merges them together, each into its own
/// target.
@MainActor  // Spelled out: a nonisolated Sendable protocol would make the class nonisolated.
final class AgentWorkspaceBroker: MCPToolHandler {
    weak var app: AppStore?
    /// `create_workspaces` calls still creating or ended within ``retryWindow``, so a repeated call
    /// makes no duplicates.
    var creationCalls: [CreationCall.Key: CreationCall] = [:]

    init(app: AppStore) {
        self.app = app
    }

    /// What the agents' adapters tell about their files; none once the app is gone.
    var agents: AgentRegistry {
        app?.services.agents ?? AgentRegistry([])
    }

    func tools() async -> [MCPTool] {
        DrakkarMCPTools.definitions(branchTypes: app?.settings.branchTypes ?? BranchName.defaultTypes, agents: agents)
    }

    func tools(forAgent agentID: String) async -> [MCPTool] {
        info(forAgent: agentID) == nil ? [] : await tools()
    }

    func instructions(forAgent agentID: String) async -> String? {
        guard let info = info(forAgent: agentID) else { return nil }
        var facts = Self.instructions(of: info.workspace, in: info.project, agents: agents)
        // The connections go by the project the user binds them to: a project of a group is its owner's.
        let owner = (info.project.owner ?? info.project).project.root
        facts.connections = app?.connections.catalog(ofProjectAt: owner.path(percentEncoded: false)) ?? []
        return facts.text
    }

    /// What the instructions say of `workspace` of `project`.
    static func instructions(
        of workspace: WorkspaceModel,
        in project: ProjectStore,
        agents: AgentRegistry
    ) -> WorkspaceToolInstructions {
        var facts = WorkspaceToolInstructions(
            project: project.project.name,
            workspace: place(of: workspace, in: project),
            folder: workspace.path,
            presetExamples: agents.presetExamples,
            ports: workspace.ports
        )
        if !workspace.isMain {
            facts.group = project.workspaceGroup(of: workspace).map { groupProjects(of: $0, in: project) }
            facts.parent = place(of: project.parentWorkspace(of: workspace) ?? project.main, in: project)
            facts.failedSetups = failedSetupProjects(of: workspace, in: project)
            if let full = project.allowedFullSetup {
                let runs = project.services.workspaceRuns.lastRuns(in: PathKey.normalized(workspace.path))
                facts.fullSetup = WorkspaceToolInstructions.FullSetup(
                    summary: SkippedSetup(command: full).summary,
                    lastRun: runs?.fullSetup
                )
            }
        } else if rootProjects(of: project) != nil {
            facts.mainProjects = project.repository.projects.map {
                WorkspaceToolInstructions.Project(name: $0.name, path: $0.path)
            }
        }
        return facts
    }

    /// How the instructions name `workspace`.
    private static func place(of workspace: WorkspaceModel, in project: ProjectStore) -> WorkspaceToolInstructions.Place
    {
        WorkspaceToolInstructions.Place(
            name: project.toolName(of: workspace),
            isMain: workspace.isMain,
            branch: workspace.branch
        )
    }

    /// The instructions' line that sends an agent to the guide before it changes workspace settings.
    static let guideLine = WorkspaceToolInstructions.guideLine

    /// The instructions' line that sends an agent to the guide before it saves an automation; Scratch's have it too.
    static let automationGuideLine = WorkspaceToolInstructions.automationGuideLine

    /// The lines that tell an agent started despite a failed setup which project is not set up.
    ///
    /// One per project of a workspace of several repositories whose last setup failed there, by the run log; the
    /// project itself in a workspace of one. Nothing in the main checkout.
    static func failedSetupLines(of workspace: WorkspaceModel, in project: ProjectStore) -> [String] {
        failedSetupProjects(of: workspace, in: project).map(WorkspaceToolInstructions.failedSetupLine(of:))
    }

    /// The projects whose last setup in `workspace` failed, by the run log: one per project of a workspace of several
    /// repositories, the project itself in a workspace of one; none in the main checkout.
    private static func failedSetupProjects(of workspace: WorkspaceModel, in project: ProjectStore) -> [String] {
        guard !workspace.isMain else { return [] }
        let runs = project.services.workspaceRuns
        var places = [(name: project.project.name, path: workspace.path)]
        if let group = project.workspaceGroup(of: workspace) {
            places = project.repository.projects.compactMap { member in
                guard !member.isRoot, let worktree = group.member(of: member.path)?.worktree else { return nil }
                return (member.name, worktree)
            }
        }
        return places.compactMap { place in
            guard let run = runs.lastRuns(in: PathKey.normalized(place.path))?.setup, !run.succeeded,
                run.result != .notApproved
            else { return nil }
            return place.name
        }
    }

    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        guard let found = info(forAgent: agentID) else { return refusal(forAgent: agentID) }
        // The agent may have just edited the files of workspace settings: the tools see them as they are now.
        for project in [found.project] + found.project.members { await project.reloadWorkspaceSettings() }
        // Re-check after await: the pane may have closed or retired meanwhile, or moved to another workspace's tab.
        guard let info = info(forAgent: agentID) else { return refusal(forAgent: agentID) }
        return await run(tool, arguments, for: info, agentID: agentID)
    }

    /// Runs workspace tool `tool` for the agent in pane `agentID`, found at `info`.
    private func run(_ tool: String, _ arguments: [String: JSONValue], for info: AgentInfo, agentID: String) async
        -> MCPToolResult
    {
        switch tool {
        case DrakkarMCPTools.workspaceInfo, DrakkarMCPTools.listWorkspaces, DrakkarMCPTools.workspaceStatus,
            DrakkarMCPTools.addWorkspaceProject:
            return await askHost(tool, arguments, agentID: agentID)
        case DrakkarMCPTools.createWorkspaces:
            return await createWorkspaces(arguments, for: info, agentID: agentID)
        case DrakkarMCPTools.mergeWorkspace:
            return await mergeWorkspace(arguments, for: info, agentID: agentID)
        case DrakkarMCPTools.deleteWorkspace:
            return await deleteWorkspace(arguments, for: info, agentID: agentID)
        default:
            return .error("Drakkar has no tool \(tool).")
        }
    }

    /// The answer to a pane Drakkar does not have, or one retired.
    static func noPane(_ agentID: String) -> MCPToolResult {
        .error(DrakkarMCPTools.noPane(agentID))
    }

    /// The answer to an agent ``info(forAgent:)`` finds no place for: its pane is gone, or its tab is in a folder
    /// that is no copy the project lists.
    func refusal(forAgent agentID: String) -> MCPToolResult {
        guard let place = app?.place(ofAgent: agentID) else { return Self.noPane(agentID) }
        return .error(
            "This agent runs in \(WorkspaceEnvironment.path(of: place.tab.workspacePath)), which is no workspace "
                + "\(place.project.project.name) lists any more: it cannot use Drakkar's workspace tools."
        )
    }

    // MARK: - Facts

    /// Where an agent runs, as the tools describe it.
    struct AgentInfo {
        let project: ProjectStore
        let workspace: WorkspaceModel
        /// The caller's tab.
        let tab: TabModel
        /// The caller's pane.
        let pane: PaneModel
        /// The caller's agent.
        let agent: AgentKind
        /// The name the tools give the caller's workspace, such as `login-form`; `main` for the main checkout.
        let workspaceName: String
    }

    func info(forAgent agentID: String) -> AgentInfo? {
        guard let app, let place = app.place(ofAgent: agentID) else { return nil }
        let workspace = place.project.workspace(of: place.tab)
        // `workspace(of:)` falls back to main for a tab in no listed copy, such as one of a workspace that went
        // outside Drakkar: its agent acts on nothing, with main's rights least of all.
        if workspace.isMain, PathKey.normalized(place.tab.workspacePath) != PathKey.normalized(place.project.main.path)
        {
            return nil
        }
        let name = place.project.toolName(of: workspace)
        return AgentInfo(
            project: place.project,
            workspace: workspace,
            tab: place.tab,
            pane: place.pane,
            agent: place.pane.kind,
            workspaceName: name
        )
    }

    /// The workspace of `project` that `name` names in the tools, or why none does.
    enum Lookup {
        case found(WorkspaceModel)
        case missing
        /// The user gave several the same name.
        case ambiguous([WorkspaceModel])
    }

    /// Finds the workspace of `project`, the main checkout included, that goes by `name` in the tools.
    func lookUp(_ name: String, in project: ProjectStore) -> Lookup {
        let named = project.workspaces(toolNamed: name)
        switch named.count {
        case 0: return .missing
        case 1: return .found(named[0])
        default: return .ambiguous(named)
        }
    }

    /// The refusal of a name that several workspaces of `project` share, with each one's branch and folder.
    static func ambiguity(of name: String, among workspaces: [WorkspaceModel], in project: ProjectStore) -> String {
        let named = workspaces.map(places(of: project).named)
        return WorkspaceToolAction.ambiguity(of: name, among: named, in: project.project.name)
    }

    /// The refusal of a name no workspace of `project` goes by.
    static func notFound(_ name: String, in project: ProjectStore) -> String {
        WorkspaceToolAction.notFound(name, in: project.project.name)
    }

    /// Has this Mac's host answer `tool` for the agent of `agentID`, with what only the window knows: of the caller's
    /// workspace for `workspace_info`, of its project's workspaces for the others; the window adds the project the
    /// host decides on for `add_workspace_project`. The preferences, the records of the workspaces of several
    /// repositories and the last runs go to the host first, which reads them itself.
    private func askHost(_ tool: String, _ arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        guard let app, let found = info(forAgent: agentID) else { return refusal(forAgent: agentID) }
        await app.services.preferences?.flush()
        await app.groupRecords.flush()
        for store in [found.project] + found.project.members { await store.services.workspaceRuns.saved() }
        // Re-check after await: the pane may have closed or retired meanwhile, or moved to another workspace's tab.
        guard let info = info(forAgent: agentID) else { return refusal(forAgent: agentID) }
        let answer =
            if tool == DrakkarMCPTools.workspaceInfo {
                await app.runInHost(
                    tool,
                    arguments: arguments,
                    agentID: agentID,
                    workspaceInfo: WorkspaceInfoFacts(syncsFiles: info.workspace.syncsAgentFiles)
                )
            } else {
                await app.runInHost(
                    tool,
                    arguments: arguments,
                    agentID: agentID,
                    rows: app.workspaceRowsFacts(of: info.project)
                )
            }
        switch answer {
        case .success(let answer):
            guard case .addProject(let add)? = answer.apply else { return answer.result }
            return await addProject(add, arguments, agentID: agentID)
        case .failure(let error):
            let check = tool == DrakkarMCPTools.addWorkspaceProject ? DrakkarMCPTools.listWorkspaces : tool
            return .error(AppStore.hostToolFailure(tool, error, check: check))
        }
    }

    static func text(of json: JSONValue) -> String {
        BacklogToolAnswers.text(of: json)
    }
}
