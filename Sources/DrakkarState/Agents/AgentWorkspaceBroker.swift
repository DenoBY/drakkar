import DrakkarCore
import DrakkarServices
import Foundation

/// Answers Drakkar's MCP tools for the agents in Drakkar's panes.
///
/// The caller is only ever the pane named by `X-Drakkar-Agent`, found with `AppStore.place(ofAgent:)`;
/// an unknown pane gets an error result. `workspace_info` reads the models; creating and listing
/// workspaces are not wired yet and answer with an error the agent can read.
@MainActor  // Spelled out: a nonisolated Sendable protocol would make the class nonisolated.
final class AgentWorkspaceBroker: MCPToolHandler {
    private weak var app: AppStore?

    init(app: AppStore) {
        self.app = app
    }

    func tools() async -> [MCPTool] {
        DrakkarMCPTools.definitions(branchTypes: app?.settings.branchTypes ?? BranchName.defaultTypes)
    }

    func instructions(forAgent agentID: String) async -> String? {
        guard let info = info(forAgent: agentID) else { return nil }
        var text = "You are running inside Drakkar, in \(info.workspaceName) of project \(info.project.project.name)"
        if let branch = info.workspace.branch {
            text += " on branch \(branch)"
        }
        text += " (folder \(WorkspaceEnvironment.path(of: info.workspace.path)))."
        for member in info.linked {
            text +=
                " Linked repository \(member.projectRoot.lastPathComponent): \(WorkspaceEnvironment.path(of: member.worktree))."
        }
        text +=
            " Drakkar's tools create workspaces, each with its own agent, for tasks to do in parallel,"
            + " and report on them."
        return text
    }

    func call(tool: String, arguments: [String: LSPAny], agentID: String) async -> MCPToolResult {
        guard let info = info(forAgent: agentID) else {
            return .error("Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools.")
        }
        switch tool {
        case DrakkarMCPTools.workspaceInfo:
            return MCPToolResult(text: Self.text(of: workspaceInfo(info)))
        default:
            return .error("\(tool) is not available yet in this version of Drakkar.")
        }
    }

    // MARK: - Facts

    /// Where an agent runs, as the tools describe it.
    private struct AgentInfo {
        let project: ProjectStore
        let workspace: WorkspaceModel
        /// `ws-3`, or `main` for the project's own checkout.
        let workspaceName: String
        let environment: [String: String]
        let linked: [WorkspaceLink.Member]
    }

    private func info(forAgent agentID: String) -> AgentInfo? {
        guard let app, let place = app.place(ofAgent: agentID) else { return nil }
        let workspace = place.project.workspace(of: place.tab)
        let environment = place.project.workspaceEnvironment(of: place.tab)
        let name =
            workspace.isMain
            ? "main" : environment[WorkspaceEnvironment.workspace] ?? workspace.folderName
        let linked = app.link(of: workspace)?.others(than: workspace.path) ?? []
        return AgentInfo(
            project: place.project,
            workspace: workspace,
            workspaceName: name,
            environment: environment,
            linked: linked
        )
    }

    private func workspaceInfo(_ info: AgentInfo) -> LSPAny {
        var object: [String: LSPAny] = [
            "workspace": .string(info.workspaceName),
            "project": .string(info.project.project.name),
            "project_root": .string(WorkspaceEnvironment.path(of: info.project.project.root)),
            "path": .string(WorkspaceEnvironment.path(of: info.workspace.path)),
            "linked": .array(
                info.linked.map { member in
                    [
                        "project": .string(member.projectRoot.lastPathComponent),
                        "path": .string(WorkspaceEnvironment.path(of: member.worktree)),
                        "base": .string(member.base),
                    ]
                }
            ),
            "projects": .array(
                (app?.projects ?? []).filter { $0 !== info.project }.map { .string($0.project.name) }
            ),
        ]
        if let branch = info.workspace.branch {
            object["branch"] = .string(branch)
        }
        if let key = info.environment[WorkspaceEnvironment.key] {
            object["workspace_key"] = .string(key)
        }
        return .object(object)
    }

    private static func text(of json: LSPAny) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Strings, arrays and objects only: encoding cannot fail.
        return (try? encoder.encode(json)).flatMap { String(bytes: $0, encoding: .utf8) } ?? "{}"
    }
}
