import DrakkarCore
import DrakkarServices
import Foundation

extension AgentWorkspaceBroker {
    /// How a listed workspace stands to the caller's.
    private enum Relation: String {
        case current = "self"
        case parent
        case child
        case sibling
    }

    /// `list_workspaces`: the caller's workspace, its parent, its children and their siblings, from the
    /// models; no git runs.
    func listWorkspaces(for info: AgentInfo) -> MCPToolResult {
        let project = info.project
        let workspace = info.workspace
        var listed: [(WorkspaceModel, Relation)] = [(workspace, .current)]
        if workspace.isMain {
            listed += project.topLevelWorkspaces.map { ($0, .child) }
        } else {
            let parent = project.parentWorkspace(of: workspace) ?? project.main
            listed.append((parent, .parent))
            listed += project.children(of: workspace).map { ($0, .child) }
            let siblings = parent.isMain ? project.topLevelWorkspaces : project.children(of: parent)
            listed += siblings.filter { $0 !== workspace }.map { ($0, .sibling) }
        }
        let entries = listed.map { model, relation in
            var object = facts(of: model, in: project)
            object["relation"] = .string(relation.rawValue)
            return LSPAny.object(object)
        }
        return MCPToolResult(text: Self.text(of: .array(entries)))
    }

    /// `workspace_status`: the facts of one workspace of the caller's project, with its line counts,
    /// its setup's error and its agent's last status.
    func workspaceStatus(_ arguments: [String: LSPAny], for info: AgentInfo) -> MCPToolResult {
        guard let name = arguments["workspace"]?.stringValue?.trimmingCharacters(in: .whitespaces), !name.isEmpty
        else { return .error("`workspace` is required: an id such as ws-4, as list_workspaces gives it.") }
        let project = info.project
        guard let workspace = find(name, in: project) else {
            if let creating = project.creatingWorkspaces.first(where: { pending in
                [pending.name, pending.title].contains { $0?.caseInsensitiveCompare(name) == .orderedSame }
            }) {
                return MCPToolResult(text: Self.text(of: Self.facts(ofCreating: creating)))
            }
            return .error("No workspace \(name) in \(project.project.name); list_workspaces shows the workspaces.")
        }
        var object = facts(of: workspace, in: project)
        let files = workspace.changedFiles == 1 ? "1 file" : "\(workspace.changedFiles) files"
        object["diff"] = .string("\(files), +\(workspace.additions) -\(workspace.deletions)")
        if case .failed(let failure) = project.setupStatus(at: workspace.path) {
            object["setup_error"] = .string(Self.lastLines(of: failure.output))
        }
        object["agent_status"] = .string(project.note(for: workspace))
        let detail = project.tabs(for: workspace).compactMap(\.statusPane).compactMap(\.statusDetail).first
        if let detail, !detail.isEmpty { object["agent_detail"] = .string(detail) }
        if !workspace.isMain {
            let parent = project.parentWorkspace(of: workspace) ?? project.main
            object["parent"] = .string(id(of: parent, in: project))
        }
        return MCPToolResult(text: Self.text(of: .object(object)))
    }

    /// What is known of a workspace still being created: its worktree exists, files are copied or its
    /// setup runs, and its agent has not started.
    private static func facts(ofCreating pending: PendingWorkspace) -> LSPAny {
        var object: [String: LSPAny] = [
            "workspace": .string(pending.name),
            "name": .string(pending.title ?? pending.name),
            "status": "setting_up",
            "created_by": .string(pending.createdBy.rawValue),
            "agent": "not running",
            "setup": "running",
            "merged": false,
        ]
        if let copied = pending.progress?.files { object["copied_files"] = .number(Double(copied)) }
        return .object(object)
    }

    /// The workspace of `project` that `name` names: its id, folder, name or branch.
    func find(_ name: String, in project: ProjectStore) -> WorkspaceModel? {
        let all = [project.main] + project.workspaces
        let keys: [(WorkspaceModel) -> String?] = [
            { self.id(of: $0, in: project) }, \.folderName, \.name, \.branch,
        ]
        for key in keys {
            if let found = all.first(where: { key($0)?.caseInsensitiveCompare(name) == .orderedSame }) { return found }
        }
        return nil
    }

    /// What the models know of a workspace: branch, task, who made it, its agent, commits, changes,
    /// setup and whether it is merged.
    private func facts(of workspace: WorkspaceModel, in project: ProjectStore) -> [String: LSPAny] {
        var object: [String: LSPAny] = [
            "workspace": .string(id(of: workspace, in: project)),
            "name": .string(workspace.isMain ? project.mainName : workspace.name),
            "path": .string(WorkspaceEnvironment.path(of: workspace.path)),
            "created_by": .string(workspace.createdBy.rawValue),
            "agent": .string(Self.agentState(of: workspace, in: project)),
            "setup": .string(Self.setupState(of: workspace, in: project)),
            "merged": .bool(workspace.isMerged),
        ]
        if let branch = workspace.branch { object["branch"] = .string(branch) }
        if let task = workspace.task { object["task"] = .string(task) }
        if let ports = workspace.ports { object["ports"] = .string(ports.label) }
        if !workspace.isMain, let ahead = workspace.commitsAhead { object["commits_ahead"] = .number(Double(ahead)) }
        if let uncommitted = workspace.isMain ? project.uncommittedCount : workspace.uncommittedCount {
            object["uncommitted_files"] = .number(Double(uncommitted))
        }
        let linked = app?.link(of: workspace)?.others(than: workspace.path) ?? []
        if !linked.isEmpty {
            object["linked"] = .array(
                linked.map { member in
                    [
                        "project": .string(member.projectRoot.lastPathComponent),
                        "path": .string(WorkspaceEnvironment.path(of: member.worktree)),
                    ]
                }
            )
        }
        return object
    }

    /// `working`, `waiting` (for the user), `done`, `idle`, `error` or `not running`, from the agent
    /// panes of the workspace's tabs.
    private static func agentState(of workspace: WorkspaceModel, in project: ProjectStore) -> String {
        let panes = project.tabs(for: workspace).flatMap(\.orderedPanes).filter { $0.kind == .claude }
        guard !panes.isEmpty else { return "not running" }
        switch AgentStatus.rollup(panes.map(\.displayStatus)) {
        // Its turn is over, but its background subagents still work.
        case .working, .waitingForAgents: return "working"
        case .needsYou: return "waiting"
        case .done: return "done"
        case .idle, .stopped: return "idle"
        case .error: return "error"
        case .exited, .notFound: return "not running"
        }
    }

    /// `waiting_for_approval`, `running`, `failed`, `skipped`, `not_run` or `ok`.
    private static func setupState(of workspace: WorkspaceModel, in project: ProjectStore) -> String {
        if project.waitsForApproval(workspace.path) { return "waiting_for_approval" }
        switch project.setupStatus(at: workspace.path) {
        case .failed(let failure): return failure.isRunning ? "running" : "failed"
        case .skipped(let setup): return setup.isRunning ? "running" : "skipped"
        case .setupReady: return "not_run"
        case .sharedDatabase, nil: return "ok"
        }
    }

    /// The end of a setup's output, enough to see why it failed.
    private static func lastLines(of output: String) -> String {
        output.split(separator: "\n", omittingEmptySubsequences: false).suffix(20).joined(separator: "\n")
    }
}
