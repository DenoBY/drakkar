import DrakkarModel
import DrakkarServices
import Foundation

/// Answers Drakkar's MCP tools for the agents in Drakkar's panes.
///
/// The caller is only ever the pane named by `X-Drakkar-Agent`, found with `AppStore.place(ofAgent:)`;
/// an unknown pane gets an error result. `create_workspaces` goes through
/// ``ProjectStore/newChildWorkspaces(parent:requests:)``; `merge_workspace` runs Review's Merge
/// (``ReviewStore/mergeForAgent(_:deleteAfter:title:caller:)``) and `delete_workspace` its Delete
/// (``ReviewStore/deleteForAgent(_:caller:)``); the other tools read the models and run no git. No tool
/// pushes, and none merges or deletes but those two, which the user asks for (SEC-5). In a folder of several
/// repositories the workspaces are of several (``WorkspaceGroup``): `create_workspaces` takes each task's
/// projects, `add_workspace_project` adds one, and `merge_workspace` refuses such a workspace for now.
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
        case DrakkarMCPTools.workspaceInfo:
            return MCPToolResult(text: Self.text(of: await workspaceInfo(info)))
        case DrakkarMCPTools.createWorkspaces:
            return await createWorkspaces(arguments, for: info, agentID: agentID)
        case DrakkarMCPTools.listWorkspaces:
            return await listWorkspaces(for: info)
        case DrakkarMCPTools.workspaceStatus:
            return await workspaceStatus(arguments, for: info)
        case DrakkarMCPTools.mergeWorkspace:
            return await mergeWorkspace(arguments, for: info, agentID: agentID)
        case DrakkarMCPTools.deleteWorkspace:
            return await deleteWorkspace(arguments, for: info, agentID: agentID)
        case DrakkarMCPTools.addWorkspaceProject:
            return await addWorkspaceProject(arguments, for: info)
        default:
            return .error("Drakkar has no tool \(tool).")
        }
    }

    /// The answer to a pane Drakkar does not have, or one retired.
    static func noPane(_ agentID: String) -> MCPToolResult {
        .error("Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools.")
    }

    /// The answer to an agent ``info(forAgent:)`` finds no place for: its pane is gone, or its tab is in a folder
    /// that is no copy the project lists.
    private func refusal(forAgent agentID: String) -> MCPToolResult {
        guard let place = app?.place(ofAgent: agentID), place.pane.retirement == nil else {
            return Self.noPane(agentID)
        }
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
        let environment: [String: String]
    }

    private func info(forAgent agentID: String) -> AgentInfo? {
        // A retired agent's workspace is gone: it may not act, as main's agent least of all.
        guard let app, let place = app.place(ofAgent: agentID), place.pane.retirement == nil else { return nil }
        let workspace = place.project.workspace(of: place.tab)
        // `workspace(of:)` falls back to main for a tab in no listed copy, such as one of a workspace that went
        // outside Drakkar: its agent acts on nothing, with main's rights least of all.
        if workspace.isMain, PathKey.normalized(place.tab.workspacePath) != PathKey.normalized(place.project.main.path)
        {
            return nil
        }
        let environment = place.project.workspaceEnvironment(of: place.tab)
        let name = place.project.toolName(of: workspace)
        return AgentInfo(
            project: place.project,
            workspace: workspace,
            tab: place.tab,
            pane: place.pane,
            agent: place.pane.kind,
            workspaceName: name,
            environment: environment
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
        let named = workspaces.map { workspace in
            WorkspaceToolAction.Named(
                name: project.toolName(of: workspace),
                branch: workspace.branch,
                path: workspace.path
            )
        }
        return WorkspaceToolAction.ambiguity(of: name, among: named, in: project.project.name)
    }

    /// The refusal of a name no workspace of `project` goes by.
    static func notFound(_ name: String, in project: ProjectStore) -> String {
        WorkspaceToolAction.notFound(name, in: project.project.name)
    }

    private func workspaceInfo(_ info: AgentInfo) async -> JSONValue {
        var object: [String: JSONValue] = [
            "workspace": .string(info.workspaceName),
            "project": .string(info.project.project.name),
            "project_root": .string(WorkspaceEnvironment.path(of: info.project.project.root)),
            "path": .string(WorkspaceEnvironment.path(of: info.workspace.path)),
        ]
        if info.workspace.isMain, Self.rootProjects(of: info.project) != nil {
            object["projects"] = .array(Self.mainProjectFacts(of: info.project))
        } else if let group = info.project.workspaceGroup(of: info.workspace) {
            object.merge(Self.groupFacts(of: group, in: info.project), uniquingKeysWith: { _, group in group })
        }
        if let branch = info.workspace.branch {
            object["branch"] = .string(branch)
        }
        if let key = info.environment[WorkspaceEnvironment.key] {
            object["workspace_key"] = .string(key)
        }
        if let ports = info.workspace.ports {
            object["ports"] = ["base": .number(Double(ports.base)), "count": .number(Double(ports.count))]
        }
        if !info.workspace.isMain {
            let parent = info.project.parentWorkspace(of: info.workspace) ?? info.project.main
            object["parent"] = .string(info.project.toolName(of: parent))
            if let branch = parent.branch { object["parent_branch"] = .string(branch) }
            if let full = fullSetupFacts(of: info) { object["full_setup"] = .object(full) }
        }
        object.merge(await agentFilesFacts(of: info), uniquingKeysWith: { _, read in read })
        return .object(object)
    }

    /// The project's full setup command and its last run in the caller's workspace; `nil` without one.
    private func fullSetupFacts(of info: AgentInfo) -> [String: JSONValue]? {
        guard let command = info.project.workspaceSettings().fullSetup else { return nil }
        var object: [String: JSONValue] = ["command": .string(command)]
        let runs = info.project.services.workspaceRuns.lastRuns(in: PathKey.normalized(info.workspace.path))
        if let run = runs?.fullSetup { object["last_run"] = .object(WorkspaceSettingsToolBroker.facts(ofSetup: run)) }
        if info.project.runsFullSetup(at: info.workspace.path) { object["now"] = "running" }
        return object
    }

    /// What `workspace_info` says of the caller's agent files: the unreadable ones, or why none were compared.
    ///
    /// Each unreadable file comes with its side, absolute path and why. Nothing for main, a workspace that
    /// does not sync its agent files, or one whose files were all read.
    private func agentFilesFacts(of info: AgentInfo) async -> [String: JSONValue] {
        guard !info.workspace.isMain, info.workspace.syncsAgentFiles else { return [:] }
        switch await info.project.agentFilesSummary(of: info.workspace) {
        case .read(let summary) where !summary.unreadable.isEmpty:
            let files = summary.unreadable.map { file -> JSONValue in
                [
                    "side": .string(file.side.rawValue),
                    "path": .string(WorkspaceEnvironment.path(of: file.folder.appending(path: file.path))),
                    "reason": .string(file.reason),
                ]
            }
            return ["synced_files_unreadable": .array(files)]
        case .failed(let reason):
            return ["synced_files": .string("could not be read — \(reason)")]
        case .notSynced, .read:
            return [:]
        }
    }

    static func text(of json: JSONValue) -> String {
        BacklogToolAnswers.text(of: json)
    }
}
