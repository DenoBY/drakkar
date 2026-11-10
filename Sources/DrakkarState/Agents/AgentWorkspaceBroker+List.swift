import DrakkarModel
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
    func listWorkspaces(for info: AgentInfo) async -> MCPToolResult {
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
        var entries: [JSONValue] = []
        for (model, relation) in listed {
            var object = await facts(of: model, in: project, for: info)
            object["relation"] = .string(relation.rawValue)
            entries.append(.object(object))
        }
        return MCPToolResult(text: Self.text(of: .array(entries)))
    }

    /// `workspace_status`: the facts of one workspace of the caller's project, with its line counts,
    /// its setup's error and its agent's last status.
    func workspaceStatus(_ arguments: [String: JSONValue], for info: AgentInfo) async -> MCPToolResult {
        guard let name = arguments["workspace"]?.stringValue?.trimmingCharacters(in: .whitespaces), !name.isEmpty
        else { return .error("`workspace` is required: a workspace's name as list_workspaces gives it.") }
        let project = info.project
        let workspace: WorkspaceModel
        switch lookUp(name, in: project) {
        case .found(let found): workspace = found
        case .ambiguous(let named): return .error(Self.ambiguity(of: name, among: named, in: project))
        case .missing:
            if let creating = project.creatingWorkspaces.first(where: { pending in
                ProjectStore.toolName(of: pending).caseInsensitiveCompare(name) == .orderedSame
            }) {
                return MCPToolResult(text: Self.text(of: Self.facts(ofCreating: creating)))
            }
            return .error(Self.notFound(name, in: project))
        }
        var object = await facts(of: workspace, in: project, for: info)
        let files = workspace.changedFiles == 1 ? "1 file" : "\(workspace.changedFiles) files"
        object["diff"] = .string("\(files), +\(workspace.additions) -\(workspace.deletions)")
        if case .failed(let failure) = project.setupStatus(at: workspace.path) {
            object["setup_error"] = .string(Self.lastLines(of: failure.output))
        }
        object["agent_status"] = .string(project.note(for: workspace))
        let detail = project.tabs(for: workspace).compactMap(\.statusPane).compactMap(\.activity).first
        if let detail, !detail.isEmpty { object["agent_detail"] = .string(detail) }
        if !workspace.isMain {
            let parent = project.parentWorkspace(of: workspace) ?? project.main
            object["parent"] = .string(project.toolName(of: parent))
        }
        return MCPToolResult(text: Self.text(of: .object(object)))
    }

    /// What is known of a workspace still being created: its worktree exists, files are copied or its
    /// setup runs, and its agent has not started.
    private static func facts(ofCreating pending: PendingWorkspace) -> JSONValue {
        var object: [String: JSONValue] = [
            "workspace": .string(ProjectStore.toolName(of: pending)),
            "status": "setting_up",
            "created_by": .string(pending.createdBy.rawValue),
            "agent": "not running",
            "setup": "running",
            "merged": false,
        ]
        if let copied = pending.progress?.files { object["copied_files"] = .number(Double(copied)) }
        return .object(object)
    }

    /// What the models know of a workspace: branch, task, who made it, its agent and when its usage limit starts
    /// over, commits, changes, setup, whether it is merged and, once its work ended, its agent's last report;
    /// shown to the agent that created the workspace, the report counts as given to it.
    private func facts(
        of workspace: WorkspaceModel,
        in project: ProjectStore,
        for info: AgentInfo
    ) async -> [String: JSONValue] {
        var object: [String: JSONValue] = [
            "workspace": .string(project.toolName(of: workspace)),
            "path": .string(WorkspaceEnvironment.path(of: workspace.path)),
            "created_by": .string(workspace.createdBy.rawValue),
            "agent": .string(Self.agentState(of: workspace, in: project)),
            "setup": .string(Self.setupState(of: workspace, in: project)),
            "merged": .bool(workspace.isMerged),
        ]
        if let branch = workspace.branch { object["branch"] = .string(branch) }
        if let task = workspace.task { object["task"] = .string(task) }
        if let full = Self.fullSetupState(of: workspace, in: project) { object["full_setup"] = .string(full) }
        if let ports = workspace.ports { object["ports"] = .string(ports.label) }
        if let resetsAt = Self.limitReset(of: workspace, in: project) { object["resets_at"] = Self.time(resetsAt) }
        if !workspace.isMain, let ahead = workspace.commitsAhead { object["commits_ahead"] = .number(Double(ahead)) }
        if let uncommitted = workspace.isMain ? project.uncommittedCount : workspace.uncommittedCount {
            object["uncommitted_files"] = .number(Double(uncommitted))
        }
        if workspace.isMain, Self.rootProjects(of: project) != nil {
            object["projects"] = .array(Self.mainProjectCounts(of: project))
        } else if let group = project.workspaceGroup(of: workspace) {
            object["projects"] = .array(Self.groupCounts(of: group, in: project))
        }
        // Last, after every fact the models gave at once: only a workspace an agent created has reports.
        if workspace.createdBy == .agent, let report = await app?.readReport(of: workspace, by: info.pane) {
            object["result"] = Self.result(report)
        }
        return object
    }

    /// `working`, `waiting` (for the user), `done`, `limit` (the usage limit), `idle`, `error` or `not running`,
    /// from the agent panes of the workspace's tabs.
    private static func agentState(of workspace: WorkspaceModel, in project: ProjectStore) -> String {
        let panes = project.tabs(for: workspace).flatMap(\.orderedPanes).filter { $0.kind.isAgent }
        // An agent that exited with code 0 shows an idle dot, yet nothing runs.
        guard panes.contains(where: { $0.exit == nil }) else { return "not running" }
        switch AgentStatus.rollup(panes.map(\.displayStatus)) {
        // Its turn is over, but its background subagents or the workspaces it created still work.
        case .working, .waiting: return "working"
        case .needsYou: return "waiting"
        case .done: return "done"
        case .limit: return "limit"
        case .idle, .stopped: return "idle"
        case .error: return "error"
        case .exited, .notFound: return "not running"
        }
    }

    /// `result`: the outcome of a workspace's last report, its text and when its usage limit starts over.
    private static func result(_ report: WorkspaceReport) -> JSONValue {
        var result: [String: JSONValue] = [
            "outcome": .string(report.outcome.rawValue), "report": .string(report.text ?? ""),
        ]
        if let resetsAt = report.resetsAt { result["resets_at"] = time(resetsAt) }
        return .object(result)
    }

    /// When the usage limit that the agent of the workspace's tabs is at starts over; `nil` unless its state is
    /// `limit` with a known time.
    private static func limitReset(of workspace: WorkspaceModel, in project: ProjectStore) -> Date? {
        let panes = project.tabs(for: workspace).flatMap(\.orderedPanes).filter { $0.kind.isAgent }
        guard panes.contains(where: { $0.exit == nil }) else { return nil }
        return AgentStatus.rollup(panes.map(\.displayStatus)).limitResetsAt
    }

    /// `2026-11-07T20:20:00+01:00`: a time for the agent, in local time with its offset.
    private static func time(_ date: Date) -> JSONValue {
        .string(date.formatted(Date.ISO8601FormatStyle(timeZone: .current)))
    }

    /// `waiting_for_approval`, `running`, `failed`, `stopped` (by the user), `skipped`, `not_run` or `ok`.
    private static func setupState(of workspace: WorkspaceModel, in project: ProjectStore) -> String {
        if project.waitsForApproval(workspace.path) { return "waiting_for_approval" }
        switch project.setupStatus(at: workspace.path) {
        case .failed(let failure): return failure.isRunning ? "running" : "failed"
        case .stopped(let failure): return failure.isRunning ? "running" : "stopped"
        case .skipped(let setup): return setup.isRunning ? "running" : "skipped"
        case .setupReady: return "not_run"
        // The full setup's own state is `full_setup`.
        case .fullSetupFailed, .fullSetupStopped, .sharedDatabase, nil: return "ok"
        }
    }

    /// `running`, `failed` or `stopped` (by the user) while the Full setup strip or the run shows it;
    /// `nil` otherwise.
    private static func fullSetupState(of workspace: WorkspaceModel, in project: ProjectStore) -> String? {
        if project.runsFullSetup(at: workspace.path) { return "running" }
        switch project.setupStatus(at: workspace.path) {
        case .fullSetupFailed(let failure): return failure.isRunning ? "running" : "failed"
        case .fullSetupStopped(let failure): return failure.isRunning ? "running" : "stopped"
        default: return nil
        }
    }

    /// The end of a setup's output, enough to see why it failed.
    static func lastLines(of output: String) -> String {
        output.split(separator: "\n", omittingEmptySubsequences: false).suffix(20).joined(separator: "\n")
    }
}
