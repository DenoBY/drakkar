import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// Answers Drakkar's MCP tools for the agents in Drakkar's panes.
///
/// The caller is only ever the pane named by `X-Drakkar-Agent`, found with `AppStore.place(ofAgent:)`;
/// an unknown pane gets an error result. Every workspace tool this Mac's host decides and words (`agent.tool`), told
/// what only the window knows (`WorkspaceInfoFacts`, `WorkspaceRowsFacts`, `CreationToolFacts`,
/// `WorkspaceChangeFacts`); the window only does what the host's answer asks of it: adds the project, makes the
/// children through
/// ``WorkspaceCreation/newChildWorkspaces(parent:requests:checksAgentSetting:notifies:asker:requester:observer:)``, or
/// holds the workspace for a Merge or Delete and shows it as Review's own
/// (``ReviewFinish/mergeForAgent(_:deleteAfter:caller:ask:)``, ``ReviewFinish/deleteForAgent(_:caller:ask:)``). No tool
/// pushes, and none merges or deletes but those two, which the user asks for (SEC-5).
@MainActor
final class AgentWorkspaceBroker {
    weak var app: (any AgentWorkspaceApp)?

    init(app: any AgentWorkspaceApp) {
        self.app = app
    }

    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        guard let found = info(forAgent: agentID) else { return refusal(forAgent: agentID) }
        // The agent may have just edited the files of workspace settings: the tools see them as they are now.
        for project in [found.project] + found.project.members { await project.settings.reload() }
        // Re-check after await: the pane may have closed or retired meanwhile, or moved to another workspace's tab.
        guard info(forAgent: agentID) != nil else { return refusal(forAgent: agentID) }
        return await run(tool, arguments, agentID: agentID)
    }

    /// Runs workspace tool `tool` for the agent in pane `agentID`.
    private func run(_ tool: String, _ arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        switch tool {
        case DrakkarMCPTools.workspaceInfo, DrakkarMCPTools.listWorkspaces, DrakkarMCPTools.workspaceStatus,
            DrakkarMCPTools.addWorkspaceProject, DrakkarMCPTools.messageWorkspace:
            return await askHost(tool, arguments, agentID: agentID)
        case DrakkarMCPTools.createWorkspaces:
            return await createWorkspaces(arguments, agentID: agentID)
        case DrakkarMCPTools.mergeWorkspace:
            return await mergeWorkspace(arguments, agentID: agentID)
        case DrakkarMCPTools.deleteWorkspace:
            return await deleteWorkspace(arguments, agentID: agentID)
        default:
            return .error(DrakkarMCPTools.noTool(tool))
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
        let folder = WorkspaceEnvironment.path(of: place.tab.workspacePath)
        return .error(DrakkarMCPTools.notListed(folder, project: place.project.project.name))
    }

    // MARK: - Facts

    /// Where an agent runs, as the tools describe it.
    struct AgentInfo {
        // swiftlint:disable:next whole_store_carried - carries the caller's project to the tools
        let project: ProjectStore
        let workspace: WorkspaceModel
        /// The caller's tab.
        let tab: TabModel
        /// The caller's pane.
        let pane: PaneModel
        /// The caller's agent.
        let agent: AgentKind
    }

    func info(forAgent agentID: String) -> AgentInfo? {
        guard let app, let place = app.place(ofAgent: agentID), Self.lists(place.tab, in: place.project) else {
            return nil
        }
        let workspace = place.project.workspace(of: place.tab)
        return AgentInfo(
            project: place.project,
            workspace: workspace,
            tab: place.tab,
            pane: place.pane,
            agent: place.pane.kind
        )
    }

    /// Whether `tab` is in a copy `project` lists: `workspace(of:)` falls back to main for one that is not, such as a
    /// tab of a workspace that went outside Drakkar, whose agent acts on nothing, with main's rights least of all.
    static func lists(_ tab: TabModel, in project: ProjectStore) -> Bool {
        let workspace = project.workspace(of: tab)
        return !workspace.isMain || PathKey.normalized(tab.workspacePath) == PathKey.normalized(project.main.path)
    }

    /// Has this Mac's host answer `tool` for the agent of `agentID`, with what only the window knows.
    ///
    /// The window tells of the caller's workspace for `workspace_info`, of its project's workspaces for the others,
    /// and adds the project the host decides on for `add_workspace_project`. The preferences, the records of the
    /// workspaces of several repositories and the last runs go to the host first, which reads them itself.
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
                    context: .pane(.workspaceInfo(WorkspaceInfoFacts(syncsFiles: info.workspace.syncsAgentFiles)))
                )
            } else {
                await app.runInHost(
                    tool,
                    arguments: arguments,
                    agentID: agentID,
                    context: .pane(.rows(app.workspaceRowsFacts(of: info.project)))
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
