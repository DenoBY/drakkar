import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The workspace tools of the machine's agents, a server's (`/mcp`) and this Mac's (`agent.tool`, through the window).
///
/// They answer by what the engine keeps of the project's worktrees, records, preferences, agents and runs, and what
/// git reads now. The window tells what only it has: what it last found in the caller's workspace
/// (`WorkspaceInfoFacts`), what it shows of the project's workspaces (`WorkspaceRowsFacts`), its Settings for
/// creations (`CreationToolFacts`) and the Merge or Delete it holds a workspace for (`WorkspaceChangeFacts`).
struct WorkspaceTools {
    /// The workspace tools the engine answers.
    static let names: Set<String> = [
        DrakkarMCPTools.workspaceInfo, DrakkarMCPTools.listWorkspaces, DrakkarMCPTools.workspaceStatus,
        DrakkarMCPTools.mergeWorkspace, DrakkarMCPTools.deleteWorkspace, DrakkarMCPTools.createWorkspaces,
        DrakkarMCPTools.addWorkspaceProject, DrakkarMCPTools.messageWorkspace,
    ]

    func answer(_ call: AgentToolCall, on engine: isolated some WorkspaceToolsEngine) async -> AgentToolAnswer {
        let (params, place, origin) = (call.params, call.place, call.origin)
        let folder = URL(filePath: place.folder, directoryHint: .isDirectory)
        // A Delete the window asks for goes by the worktrees and markers the window just read.
        let project = await ToolProject.read(
            of: place,
            holding: folder,
            rows: params.context.rows,
            names: Self.workspaceNamed(in: params.arguments),
            readAgain: Self.isChange(params.context),
            on: engine
        )
        // Re-check after await: the pane may have been forgotten or retired meanwhile.
        guard engine.toolPlace(of: params.agentID) == place else {
            return AgentToolAnswer(text: DrakkarMCPTools.noPane(params.agentID), isError: true)
        }
        let caller = project.workspace(holding: folder)
        switch params.tool {
        case DrakkarMCPTools.workspaceInfo:
            let info = await workspaceInfo(caller, in: project, for: call, on: engine)
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: info))
        case DrakkarMCPTools.listWorkspaces:
            return await listWorkspaces(
                for: caller,
                in: project,
                agentID: params.agentID,
                rows: params.context.rows,
                on: engine
            )
        case DrakkarMCPTools.workspaceStatus:
            return await workspaceStatus(
                params.arguments,
                in: project,
                agentID: params.agentID,
                rows: params.context.rows,
                on: engine
            )
        case DrakkarMCPTools.mergeWorkspace:
            return await mergeWorkspace(call, from: caller, in: project, on: engine)
        case DrakkarMCPTools.createWorkspaces:
            return await answerCreation(call, from: caller, in: project, on: engine)
        case DrakkarMCPTools.addWorkspaceProject:
            let window = origin.flatMap { origin in
                params.context.rows.map { WindowCall(origin: origin, agentID: params.agentID, rows: $0) }
            }
            return await engine.addWorkspaceProject(
                params.arguments,
                from: caller,
                in: project,
                window: window
            )
        case DrakkarMCPTools.deleteWorkspace:
            return await deleteWorkspace(call, from: caller, in: project, on: engine)
        case DrakkarMCPTools.messageWorkspace:
            return await messageWorkspace(call, from: caller, in: project, on: engine)
        default:
            return AgentToolAnswer(text: DrakkarMCPTools.noTool(params.tool), isError: true)
        }
    }

    /// `create_workspaces` for the agent's own call, or for this Mac's window `origin`, which makes the children and
    /// tells what only it knows.
    private func answerCreation(
        _ call: AgentToolCall,
        from caller: ToolWorkspace,
        in project: ToolProject,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> AgentToolAnswer {
        let (params, place) = (call.params, call.place)
        guard let origin = call.origin else {
            return await engine.createWorkspaces(
                params.arguments,
                from: caller,
                in: project,
                at: place,
                agentID: params.agentID
            )
        }
        guard case .pane(.creation(let facts, let rows)) = params.context else {
            return AgentToolAnswer(text: DrakkarMCPTools.noTool(params.tool), isError: true)
        }
        let window = CreationWindow(call: WindowCall(origin: origin, agentID: params.agentID, rows: rows), facts: facts)
        return await engine.createForWindow(
            params.arguments,
            from: caller,
            in: project,
            at: place,
            window: window
        )
    }

    /// Whether the window asks for a Merge or Delete it holds the workspace for.
    private static func isChange(_ context: ToolContext) -> Bool {
        if case .pane(.change) = context { true } else { false }
    }

    /// The workspace a tool's `arguments` name, `nil` for none or a blank name.
    static func workspaceNamed(in arguments: [String: JSONValue]) -> String? {
        let named = arguments["workspace"]?.stringValue?.trimming(.whitespaces)
        return named?.isEmpty == false ? named : nil
    }

    // MARK: - Instructions

    static func instructionsPlace(of workspace: ToolWorkspace) -> WorkspaceToolInstructions.Place {
        WorkspaceToolInstructions.Place(name: workspace.name, isMain: workspace.isMain, branch: workspace.branch)
    }

    /// The projects of a workspace of several repositories: those it holds at their worktrees, the folder's others at
    /// their main checkouts.
    static func instructionsGroup(_ group: WorkspaceGroup, in project: ToolProject)
        -> WorkspaceToolInstructions
        .Group
    {
        let own = group.members.map {
            WorkspaceToolInstructions.Project(name: $0.project.lastPathComponent, path: $0.worktree)
        }
        let readOnly = (project.rootProjects ?? []).filter { root in
            PathKey.normalized(root.path) != PathKey.normalized(project.root) && group.member(of: root.path) == nil
        }
        return WorkspaceToolInstructions.Group(own: own, readOnly: readOnly)
    }

    // MARK: - Reading

    /// `workspace_info`: the caller's workspace, its project, parent, ports and projects, its full setup and the synced
    /// files a side could not read.
    ///
    /// - Parameters:
    ///   - workspace: The caller's workspace.
    ///   - project: Its project.
    ///   - call: The call, with what this Mac's window told of it.
    ///   - engine: The engine that answers.
    /// - Returns: The answer's object.
    private func workspaceInfo(
        _ workspace: ToolWorkspace,
        in project: ToolProject,
        for call: AgentToolCall,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> JSONValue {
        let place = call.place
        let told: WorkspaceInfoFacts? =
            if case .pane(.workspaceInfo(let facts)) = call.params.context { facts } else { nil }
        var object: [String: JSONValue] = [
            "workspace": .string(workspace.name),
            "project": .string(project.name),
            "project_root": .string(WorkspaceEnvironment.path(of: project.root)),
            "path": .string(WorkspaceEnvironment.path(of: workspace.path)),
        ]
        if workspace.isMain, let roots = project.rootProjects {
            object["projects"] = .array(await mainProjectFacts(roots, on: engine))
        } else if let group = workspace.group {
            object.merge(await groupFacts(of: group, in: project, on: engine)) { _, group in group }
        }
        if let branch = workspace.branch { object["branch"] = .string(branch) }
        // Only a pane at a workspace's own folder gets its key, as its variables.
        if !workspace.isMain, workspace.isWorkspace,
            PathKey.normalized(place.folder) == workspace.key,
            let key = WorkspaceEnvironment.variables(for: workspace.path)[WorkspaceEnvironment.key]
        {
            object["workspace_key"] = .string(key)
        }
        if let ports = workspace.ports {
            object["ports"] = ["base": .number(Double(ports.base)), "count": .number(Double(ports.count))]
        }
        guard !workspace.isMain else { return .object(object) }
        object["creator"] = creatorFacts(of: workspace, in: project, for: call.params.agentID, on: engine)
        let parent = project.parent(of: workspace)
        object["parent"] = .string(parent.name)
        if let branch = parent.branch { object["parent_branch"] = .string(branch) }
        if let full = await fullSetupFacts(of: workspace, in: project, told: told, on: engine) {
            object["full_setup"] = .object(full)
        }
        if told?.syncsFiles != false {
            object.merge(await syncedFilesFacts(of: workspace, on: engine)) { _, read in read }
        }
        return .object(object)
    }

    /// What `workspace_info` says of each project of the main checkout of a folder of several repositories: its name,
    /// folder and branch.
    private func mainProjectFacts(
        _ roots: [WorkspaceToolInstructions.Project],
        on engine: isolated some WorkspaceToolsEngine
    ) async
        -> [JSONValue]
    {
        var projects: [JSONValue] = []
        for root in roots {
            var entry: [String: JSONValue] = [
                "project": .string(root.name), "path": .string(WorkspaceEnvironment.path(of: root.path)),
            ]
            if let branch = try? await engine.deleter.git.status(in: root.path).branch {
                entry["branch"] = .string(branch)
            }
            projects.append(.object(entry))
        }
        return projects
    }

    /// What `workspace_info` says of a workspace of several repositories: the projects its agent may change, each with
    /// its worktree, base and the branch checked out there, and the others at their original folders, read-only.
    private func groupFacts(
        of group: WorkspaceGroup,
        in project: ToolProject,
        on engine: isolated some WorkspaceToolsEngine
    ) async
        -> [String: JSONValue]
    {
        var own: [JSONValue] = []
        for member in group.members {
            let key = PathKey.normalized(member.worktree)
            let listed = await engine.lists.current(of: member.project)?.entries.first {
                PathKey.normalized($0.worktree.path) == key
            }
            own.append(
                [
                    "project": .string(member.project.lastPathComponent),
                    "path": .string(WorkspaceEnvironment.path(of: member.worktree)),
                    "base": .string(member.base),
                    "branch": .string(listed?.worktree.branch ?? group.branch),
                ]
            )
        }
        let readOnly = Self.instructionsGroup(group, in: project).readOnly.map { root -> JSONValue in
            ["project": .string(root.name), "path": .string(WorkspaceEnvironment.path(of: root.path))]
        }
        return ["projects": .array(own), "read_only": .array(readOnly)]
    }

    /// The project's full setup command, its last run in `workspace` and whether it runs there now; `nil` without one,
    /// or while the preferences are not known.
    private func fullSetupFacts(
        of workspace: ToolWorkspace,
        in project: ToolProject,
        told: WorkspaceInfoFacts?,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> [String: JSONValue]? {
        let known =
            told == nil
            ? engine.macSettings?.preferences(of: project.root)
            : await engine.preferences.entry(for: project.root)
        guard let known, let command = await engine.maker.settings(of: project.root, preferences: known).fullSetup
        else {
            return nil
        }
        var object: [String: JSONValue] = ["command": .string(command)]
        if let run = await engine.runLog.load().workspaces[workspace.key]?.fullSetup {
            object["last_run"] = .object(WorkspaceSettingsWords.setupRun(run))
        }
        if await engine.runningNow().at(workspace.key) == .fullSetup {
            object["now"] = "running"
        }
        return object
    }

    /// The synced files of `workspace` a side could not read, each with its side, absolute path and why, or why none
    /// were compared; nothing for a workspace that does not sync them, or one whose files were all read.
    private func syncedFilesFacts(of workspace: ToolWorkspace, on engine: isolated some WorkspaceToolsEngine) async
        -> [String: JSONValue]
    {
        switch await engine.deleter.agentFiles.summary(of: workspace.path) {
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

    /// How a listed workspace stands to the caller's.
    private enum Relation: String {
        case current = "self"
        case parent
        case child
        case sibling
    }

    /// `list_workspaces`: the caller's workspace, its parent, its children and their siblings, in the order of the
    /// window's sidebar when it tells it.
    private func listWorkspaces(
        for workspace: ToolWorkspace,
        in project: ToolProject,
        agentID: String,
        rows: WorkspaceRowsFacts?,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> AgentToolAnswer {
        let shown = await shown(rows, on: engine)
        let inOrder = { (workspaces: [ToolWorkspace]) in Self.inSidebarOrder(workspaces, rows) }
        var listed: [(ToolWorkspace, Relation)] = [(workspace, .current)]
        if workspace.isMain {
            listed += inOrder(project.children(of: project.main)).map { ($0, .child) }
        } else {
            let parent = project.parent(of: workspace)
            listed.append((parent, .parent))
            listed += inOrder(project.children(of: workspace)).map { ($0, .child) }
            listed += inOrder(project.children(of: parent)).filter { $0.key != workspace.key }.map { ($0, .sibling) }
        }
        var entries: [JSONValue] = []
        for (listedWorkspace, relation) in listed {
            var object = await facts(of: listedWorkspace, in: project, for: agentID, shown: shown, on: engine)
            object["relation"] = .string(relation.rawValue)
            entries.append(.object(object))
        }
        return AgentToolAnswer(text: BacklogToolAnswers.text(of: .array(entries)))
    }

    /// `workspaces` in the order of the window's sidebar, those it does not show after the others in the engine's.
    private static func inSidebarOrder(_ workspaces: [ToolWorkspace], _ rows: WorkspaceRowsFacts?) -> [ToolWorkspace] {
        guard let rows else { return workspaces }
        return workspaces.enumerated()
            .sorted { lhs, rhs in
                (rows.order(of: lhs.element.key) ?? Int.max, lhs.offset)
                    < (rows.order(of: rhs.element.key) ?? Int.max, rhs.offset)
            }
            .map(\.element)
    }

    /// `workspace_status`: the facts of one workspace of the caller's project, with its line counts and its parent; one
    /// still being made, as being set up.
    private func workspaceStatus(
        _ arguments: [String: JSONValue],
        in project: ToolProject,
        agentID: String,
        rows: WorkspaceRowsFacts?,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> AgentToolAnswer {
        guard let name = arguments["workspace"]?.stringValue?.trimming(.whitespaces), !name.isEmpty
        else { return AgentToolAnswer(text: WorkspaceToolAction.requiredName, isError: true) }
        if project.workspaces(named: name).isEmpty,
            let creating = creating(name, in: project, rows: rows, on: engine)
        {
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: creating))
        }
        let workspace: ToolWorkspace
        switch WorkspaceToolAction.lookUp(name, in: project.places) {
        case .success(let found): workspace = found
        case .failure(let refusal): return AgentToolAnswer(text: refusal.message, isError: true)
        }
        var object = await facts(
            of: workspace,
            in: project,
            for: agentID,
            shown: await shown(rows, on: engine),
            withDiff: true,
            on: engine
        )
        if !workspace.isMain { object["parent"] = .string(project.parent(of: workspace).name) }
        return AgentToolAnswer(text: BacklogToolAnswers.text(of: .object(object)))
    }

    /// What `workspace_status` says of the workspace `name` while it is being made: one the window creates when it
    /// tells its rows, else one the engine's agents asked for; `nil` for none.
    func creating(
        _ name: String,
        in project: ToolProject,
        rows: WorkspaceRowsFacts?,
        on engine: isolated some WorkspaceToolsEngine
    ) -> JSONValue? {
        let asked = name.lowercased()
        if let rows {
            guard let creating = rows.creating.first(where: { $0.name.lowercased() == asked }) else { return nil }
            return WorkspaceToolFacts.creating(
                creating.name,
                createdBy: creating.createdBy,
                copiedFiles: creating.copiedFiles
            )
        }
        let named = project.key + "\n" + asked
        guard engine.isNamedByCreation(named)
        else { return nil }
        return WorkspaceToolFacts.creating(name, createdBy: .agent, copiedFiles: nil)
    }
}
