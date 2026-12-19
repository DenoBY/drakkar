import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A workspace of a project as the engine's workspace tools see it: a worktree the project lists, a workspace of
/// several repositories by its record, or the main checkout.
struct ToolWorkspace: Sendable {
    /// Its name in Drakkar's tools; `main` for the main checkout.
    var name: String
    var path: URL
    var isMain: Bool
    var branch: String?
    /// Its worktree's entry; `nil` for the main checkout of a folder without git and a workspace of several.
    var entry: ClassifiedWorktree?
    /// The record of a workspace of several repositories.
    var group: WorkspaceGroup?
    /// The block of ports of a workspace of several repositories, as its projects' markers keep it.
    var groupPorts: PortBlock?
    /// The workspace an agent's copy is shown under; `nil` for one of the main checkout and any other worktree.
    var copyParent: URL?

    var key: String { PathKey.normalized(path) }

    /// True for a workspace Drakkar made, of one repository or of several.
    var isWorkspace: Bool {
        group != nil || entry?.kind.isWorkspace == true
    }

    var createdBy: WorkspaceCreator {
        group?.createdBy ?? entry?.marker?.createdBy ?? .user
    }

    var task: String? { group?.task ?? entry?.marker?.task }

    /// The normalized path of the worktree it was made from, or an agent's copy is shown under; `nil` for one made
    /// from the main checkout.
    var parentKey: String? {
        if let group { return group.parent.map(PathKey.normalized) }
        guard isWorkspace else { return copyParent.map(PathKey.normalized) }
        return entry?.parent.map(PathKey.normalized)
    }

    /// Its block of ports: a workspace of several repositories has its whole block, as its folder's panes get it.
    var ports: PortBlock? {
        if group != nil { return groupPorts }
        guard let marker = entry?.marker else { return nil }
        return marker.groupPorts ?? marker.ports
    }
}

/// What the engine knows of the project of an agent that calls a workspace tool, read once for the call.
struct ToolProject: Sendable {
    /// The main checkout, the root of a folder of several repositories.
    var root: URL
    /// The project's name, as the client that placed the pane named it.
    var name: String
    var layout: WorktreeLayout?
    /// The worktrees the project lists; `nil` while the engine cannot read them.
    var listed: Inventory?
    var main: ToolWorkspace
    /// Its workspaces, the main checkout left out.
    var workspaces: [ToolWorkspace]
    /// The repositories of a folder of several, its own left out, in the folder's order.
    var nested: [URL]
    /// True when the root is a repository itself.
    var rootIsRepository: Bool

    /// The normalized path of the root.
    var key: String { PathKey.normalized(root) }

    /// The projects of a folder of several repositories, the root first when it is one; `nil` for one repository.
    var rootProjects: [WorkspaceToolInstructions.Project]? {
        guard !nested.isEmpty else { return nil }
        let own = rootIsRepository ? [WorkspaceToolInstructions.Project(name: root.lastPathComponent, path: root)] : []
        return own + nested.map { WorkspaceToolInstructions.Project(name: $0.lastPathComponent, path: $0) }
    }

    /// The worktrees the project lists that are no workspaces of it, such as agents' copies and external worktrees.
    var others: [ToolWorkspace]

    /// The place whose folder holds `folder`, the deepest one.
    ///
    /// A workspace, a worktree that is no workspace, or the main checkout for a folder inside the root that no worktree
    /// holds. A folder outside all of them is a place of its own, which is no workspace and acts on none.
    func workspace(holding folder: URL) -> ToolWorkspace {
        let key = PathKey.normalized(folder)
        let holding = (workspaces + others).filter { PathKey.isWithin(key, $0.key) }
        if let deepest = holding.max(by: { $0.key.count < $1.key.count }) { return deepest }
        if PathKey.isWithin(key, main.key) { return main }
        return ToolWorkspace(name: folder.lastPathComponent, path: folder, isMain: false)
    }

    /// True when `folder` is in a worktree the project lists, or in the main checkout outside the folders its layout
    /// makes workspaces in: there a worktree made a moment ago may not be listed yet.
    func lists(_ folder: URL) -> Bool {
        let workspace = workspace(holding: folder)
        guard workspace.isMain else { return workspace.entry != nil || workspace.group != nil }
        let key = PathKey.normalized(folder)
        guard key != main.key else { return true }
        guard layout != nil else { return false }
        return !isMadeIn(key)
    }

    /// True when one of `folders`, such as the window's rows, lies where the project's workspaces are made and the
    /// list holds no worktree there: one made a moment ago, before the watches told the list of it.
    func misses(_ folders: [URL]) -> Bool {
        folders.contains { isMadeIn(PathKey.normalized($0)) && !lists($0) }
    }

    /// True when the normalized `key` lies in a folder the project's layout makes workspaces in.
    private func isMadeIn(_ key: String) -> Bool {
        guard let layout else { return false }
        let made = [
            layout.workspacesFolder(project: root),
            root.appending(path: layout.inRepositoryFolder, directoryHint: .isDirectory),
        ]
        return made.contains { PathKey.isWithin(key, PathKey.normalized($0)) }
    }

    /// True while it lists a workspace git added and Drakkar has not yet written the marker of, which names its parent
    /// and task.
    var listsUnmarked: Bool {
        workspaces.contains { $0.entry?.kind == .workspace && $0.entry?.marker == nil }
    }

    /// The main checkout and the workspaces that go by `name` in the tools, ignoring case.
    func workspaces(named name: String) -> [ToolWorkspace] {
        ([main] + workspaces).filter { $0.name.lowercased() == name.lowercased() }
    }

    /// The workspace `workspace` merges into: its parent while listed, else the main checkout.
    func parent(of workspace: ToolWorkspace) -> ToolWorkspace {
        guard let key = workspace.parentKey else { return main }
        return workspaces.first { $0.key == key } ?? main
    }

    /// The workspaces made from `workspace`, the main checkout's being those made from no listed one.
    func children(of workspace: ToolWorkspace) -> [ToolWorkspace] {
        workspaces.filter { parent(of: $0).key == workspace.key }
    }

    /// Its workspaces as the rule of who may act on which reads them: a worktree that is no workspace, such as an
    /// agent's copy, merges into none.
    var places: WorkspaceToolAction.Places<ToolWorkspace> {
        WorkspaceToolAction.Places(
            project: name,
            find: workspaces(named:),
            named: { WorkspaceToolAction.Named(name: $0.name, branch: $0.branch, path: $0.path) },
            isMain: \.isMain,
            isSame: { $0.key == $1.key },
            parent: { $0.isWorkspace ? parent(of: $0) : nil }
        )
    }
}

// The workspace tools, answered by the engine for a server's agents (`/mcp`) and this Mac's (`agent.tool`, through the
// window): what the engine keeps of the project's worktrees, records, preferences, agents and runs, and what git reads
// now. The window tells what only it has: what it last found in the caller's workspace (`WorkspaceInfoFacts`), what it
// shows of the project's workspaces (`WorkspaceRowsFacts`), its Settings for creations (`CreationToolFacts`) and the
// Merge or Delete it holds a workspace for (`WorkspaceChangeFacts`).
extension HostEngine {
    /// The workspace tools the engine answers.
    static let workspaceToolNames: Set<String> = [
        DrakkarMCPTools.workspaceInfo, DrakkarMCPTools.listWorkspaces, DrakkarMCPTools.workspaceStatus,
        DrakkarMCPTools.mergeWorkspace, DrakkarMCPTools.deleteWorkspace, DrakkarMCPTools.createWorkspaces,
        DrakkarMCPTools.addWorkspaceProject,
    ]

    /// The definitions of the workspace tools the engine answers.
    static func workspaceToolDefinitions(agents: AgentRegistry, branchTypes: [String]) -> [MCPTool] {
        DrakkarMCPTools.definitions(branchTypes: branchTypes, agents: agents).filter {
            workspaceToolNames.contains($0.name)
        }
    }

    /// Runs workspace tool `params.tool` for the agent placed in `place`, for the client `origin`, `nil` for the
    /// agent's own call to `/mcp`.
    func answerWorkspaceTool(_ params: AgentToolParams, at place: AgentWorkspace, origin: String?) async
        -> AgentToolAnswer
    {
        let folder = URL(filePath: place.folder, directoryHint: .isDirectory)
        // A Delete the window asks for goes by the worktrees and markers the window just read.
        let project = await toolProject(
            of: place,
            holding: folder,
            rows: params.context.rows,
            names: Self.workspaceNamed(in: params.arguments),
            readAgain: Self.isChange(params.context)
        )
        // Re-check after await: the pane may have been forgotten or retired meanwhile.
        guard toolPlace(of: params.agentID) == place else {
            return AgentToolAnswer(text: Self.unknownPane(params.agentID), isError: true)
        }
        let caller = project.workspace(holding: folder)
        switch params.tool {
        case DrakkarMCPTools.workspaceInfo:
            let told: WorkspaceInfoFacts? =
                if case .pane(.workspaceInfo(let facts)) = params.context { facts } else { nil }
            let info = await workspaceInfo(caller, in: project, at: place, told: told)
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: info))
        case DrakkarMCPTools.listWorkspaces:
            return await listWorkspaces(for: caller, in: project, agentID: params.agentID, rows: params.context.rows)
        case DrakkarMCPTools.workspaceStatus:
            return await workspaceStatus(
                params.arguments,
                in: project,
                agentID: params.agentID,
                rows: params.context.rows
            )
        case DrakkarMCPTools.mergeWorkspace:
            return await mergeWorkspace(params, from: caller, in: project, at: place, origin: origin)
        case DrakkarMCPTools.createWorkspaces:
            return await answerCreation(params, from: caller, in: project, at: place, origin: origin)
        case DrakkarMCPTools.addWorkspaceProject:
            let window = origin.flatMap { origin in
                params.context.rows.map { WindowCall(origin: origin, agentID: params.agentID, rows: $0) }
            }
            return await addWorkspaceProject(params.arguments, from: caller, in: project, window: window)
        case DrakkarMCPTools.deleteWorkspace:
            return await deleteWorkspace(params, from: caller, in: project, at: place, origin: origin)
        default:
            return AgentToolAnswer(text: DrakkarMCPTools.noTool(params.tool), isError: true)
        }
    }

    /// `create_workspaces` for the agent's own call, or for this Mac's window `origin`, which makes the children and
    /// tells what only it knows.
    private func answerCreation(
        _ params: AgentToolParams,
        from caller: ToolWorkspace,
        in project: ToolProject,
        at place: AgentWorkspace,
        origin: String?
    ) async -> AgentToolAnswer {
        guard let origin else {
            return await createWorkspaces(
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
        return await createForWindow(params.arguments, from: caller, in: project, at: place, window: window)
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

    /// What the engine knows now of the project of the pane placed in `place`, its list read again first when asked to
    /// or when it may lag behind the disk: at `folder`, the caller's, at a row the window shows in `rows`, or for the
    /// workspace the call `names`.
    ///
    /// A worktree made a moment ago is in the folder before the watches tell the list of it, and in git's list before
    /// its marker: the list read in between holds it without its parent until the watches tell of the marker.
    func toolProject(
        of place: AgentWorkspace,
        holding folder: URL,
        rows: WorkspaceRowsFacts? = nil,
        names named: String? = nil,
        readAgain: Bool = false
    ) async -> ToolProject {
        let project = await toolProject(of: place)
        let shown = (rows?.rows ?? []).map { URL(filePath: $0.path, directoryHint: .isDirectory) }
        // A list that lags may hold one workspace of a name two share, or none: a name is found only in a fresh one.
        let namesWorkspace = named != nil
        guard readAgain || namesWorkspace || !project.lists(folder) || project.listsUnmarked || project.misses(shown)
        else { return project }
        await lists.readAgain(project.root)
        return await toolProject(of: place)
    }

    /// What the engine knows now of the project of the pane placed in `place`.
    func toolProject(of place: AgentWorkspace) async -> ToolProject {
        let root = URL(filePath: place.project, directoryHint: .isDirectory)
        let rootKey = PathKey.normalized(root)
        let names = await preferences.entry(for: root).workspaceNames
        let listed = await lists.current(of: root)
        var workspaces: [ToolWorkspace] = []
        var otherEntries: [ClassifiedWorktree] = []
        var main = ToolWorkspace(name: Self.mainToolName, path: root, isMain: true)
        for entry in listed?.entries ?? [] {
            if entry.kind == .main {
                main.branch = entry.worktree.branch
                main.entry = entry
            }
            // A project's worktree of a workspace of several repositories is listed by its record.
            guard entry.kind.isWorkspace else {
                if entry.kind != .main { otherEntries.append(entry) }
                continue
            }
            guard entry.marker?.groupID == nil else { continue }
            let key = PathKey.normalized(entry.worktree.path)
            let name = WorkspaceTitle.shown(
                renamed: names[key],
                branch: entry.kind == .workspace ? await workingBranch(of: entry) : nil,
                folderName: entry.marker?.name ?? entry.worktree.path.lastPathComponent
            )
            workspaces.append(
                ToolWorkspace(
                    name: name,
                    path: entry.worktree.path,
                    isMain: false,
                    branch: entry.worktree.branch,
                    entry: entry
                )
            )
        }
        for group in await groups.load() where PathKey.normalized(group.root) == rootKey {
            let name = WorkspaceTitle.shown(
                renamed: names[PathKey.normalized(group.folder)],
                branch: group.branch,
                folderName: group.name
            )
            workspaces.append(
                ToolWorkspace(
                    name: name,
                    path: group.folder,
                    isMain: false,
                    branch: group.branch,
                    group: group,
                    groupPorts: await ports(of: group, listed: listed)
                )
            )
        }
        let workspaceKeys = Set(workspaces.map(\.key))
        let others = otherEntries.map { entry in
            var copyParent: URL?
            if case .agent = entry.kind {
                copyParent = listed?.copyParent(of: entry, root: root, workspaces: workspaceKeys)
            }
            return ToolWorkspace(
                name: entry.marker?.name ?? entry.worktree.path.lastPathComponent,
                path: entry.worktree.path,
                isMain: false,
                branch: entry.worktree.branch,
                entry: entry,
                copyParent: copyParent
            )
        }
        return ToolProject(
            root: root,
            name: place.projectName ?? root.lastPathComponent,
            layout: await lists.layout(of: root) ?? editScopes.folderLayout(of: root),
            listed: listed,
            main: main,
            workspaces: workspaces,
            nested: NestedRepositories.firstLevel(in: root).sorted { $0.lastPathComponent < $1.lastPathComponent },
            rootIsRepository: listed != nil || NestedRepositories.holdsRepository(root),
            others: others
        )
    }

    /// The name of the main checkout in Drakkar's tools.
    static let mainToolName = "main"

    /// The branch the workspace of `entry` works on: the one checked out, or while a rebase stopped in it the one that
    /// rebase replays, which git has no longer checked out.
    private func workingBranch(of entry: ClassifiedWorktree) async -> String? {
        if let branch = entry.worktree.branch { return branch }
        guard let stopped = try? await deleter.git.operationInProgress(in: entry.worktree.path), stopped.isRebase
        else { return nil }
        return stopped.branch
    }

    /// The block of ports of the workspace of several repositories `group`, as the markers of its projects' worktrees
    /// keep it, the root's own first; `nil` until one has it.
    private func ports(of group: WorkspaceGroup, listed: Inventory?) async -> PortBlock? {
        let inGroup = { (entry: ClassifiedWorktree) in
            entry.marker?.groupID == group.id ? entry.marker?.groupPorts : nil
        }
        if let own = listed?.entries.lazy.compactMap(inGroup).first { return own }
        for member in group.members {
            if let ports = await lists.current(of: member.project)?.entries.lazy.compactMap(inGroup).first {
                return ports
            }
        }
        return nil
    }

    // MARK: - Instructions

    /// What Drakkar's MCP server tells the agent of the pane `agentID` where it runs; `nil` for a pane the engine does
    /// not know or one outside every project.
    func instructions(forAgent agentID: String) async -> String? {
        guard let place = toolPlace(of: agentID) else { return nil }
        let folder = URL(filePath: place.folder, directoryHint: .isDirectory)
        let project = await toolProject(of: place, holding: folder)
        let workspace = project.workspace(holding: folder)
        var facts = WorkspaceToolInstructions(
            project: project.name,
            workspace: Self.instructionsPlace(of: workspace),
            folder: workspace.path,
            presetExamples: deleter.agents.presetExamples,
            ports: workspace.ports
        )
        // A host without automations does not send the agent to their guide.
        facts.hasAutomationTools = automationParts != nil
        facts.connections = await connectionCatalog(for: .project(place.project))
        if workspace.isMain {
            facts.mainProjects = project.rootProjects
            return facts.text
        }
        facts.parent = Self.instructionsPlace(of: project.parent(of: workspace))
        if let group = workspace.group { facts.group = Self.instructionsGroup(group, in: project) }
        let runs = await runLog.load()
        if workspace.group == nil, let full = await allowedFullSetup(of: project) {
            facts.fullSetup = WorkspaceToolInstructions.FullSetup(
                summary: full,
                lastRun: runs.workspaces[workspace.key]?.fullSetup
            )
        }
        let places =
            workspace.group.map { group in group.members.map { ($0.project.lastPathComponent, $0.worktree) } }
            ?? [(project.name, workspace.path)]
        facts.failedSetups = places.compactMap { name, path in
            guard let run = runs.workspaces[PathKey.normalized(path)]?.setup, !run.succeeded,
                run.result != .notApproved
            else { return nil }
            return name
        }
        return facts.text
    }

    /// The project's full setup on one line when it runs without asking, as the Mac last told its settings; `nil`
    /// without one, or while it waits for the user.
    private func allowedFullSetup(of project: ToolProject) async -> String? {
        guard let preferences = flows.macSettings?.preferences(of: project.root) else { return nil }
        let settings = await maker.settings(of: project.root, preferences: preferences)
        guard let full = settings.fullSetup,
            WorkspaceSettingsWords.Commands(settings: settings, preferences: preferences).runsWithoutAsking
        else { return nil }
        return WorkspaceSettingsWords.summary(of: full)
    }

    private static func instructionsPlace(of workspace: ToolWorkspace) -> WorkspaceToolInstructions.Place {
        WorkspaceToolInstructions.Place(name: workspace.name, isMain: workspace.isMain, branch: workspace.branch)
    }

    /// The projects of a workspace of several repositories: those it holds at their worktrees, the folder's others at
    /// their main checkouts.
    private static func instructionsGroup(_ group: WorkspaceGroup, in project: ToolProject)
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
    ///   - place: Where the engine placed the caller's pane.
    ///   - told: What this Mac's window told of the call, `nil` for the agent's own call to `/mcp`.
    /// - Returns: The answer's object.
    private func workspaceInfo(
        _ workspace: ToolWorkspace,
        in project: ToolProject,
        at place: AgentWorkspace,
        told: WorkspaceInfoFacts?
    ) async -> JSONValue {
        var object: [String: JSONValue] = [
            "workspace": .string(workspace.name),
            "project": .string(project.name),
            "project_root": .string(WorkspaceEnvironment.path(of: project.root)),
            "path": .string(WorkspaceEnvironment.path(of: workspace.path)),
        ]
        if workspace.isMain, let roots = project.rootProjects {
            object["projects"] = .array(await mainProjectFacts(roots))
        } else if let group = workspace.group {
            object.merge(await groupFacts(of: group, in: project)) { _, group in group }
        }
        if let branch = workspace.branch { object["branch"] = .string(branch) }
        // Only a pane at a workspace's own folder gets its key, as its variables.
        if !workspace.isMain, workspace.isWorkspace,
            PathKey.normalized(URL(filePath: place.folder, directoryHint: .isDirectory)) == workspace.key,
            let key = WorkspaceEnvironment.variables(for: workspace.path)[WorkspaceEnvironment.key]
        {
            object["workspace_key"] = .string(key)
        }
        if let ports = workspace.ports {
            object["ports"] = ["base": .number(Double(ports.base)), "count": .number(Double(ports.count))]
        }
        guard !workspace.isMain else { return .object(object) }
        let parent = project.parent(of: workspace)
        object["parent"] = .string(parent.name)
        if let branch = parent.branch { object["parent_branch"] = .string(branch) }
        if let full = await fullSetupFacts(of: workspace, in: project, told: told) {
            object["full_setup"] = .object(full)
        }
        if told?.syncsFiles != false {
            object.merge(await syncedFilesFacts(of: workspace)) { _, read in read }
        }
        return .object(object)
    }

    /// What `workspace_info` says of each project of the main checkout of a folder of several repositories: its name,
    /// folder and branch.
    private func mainProjectFacts(_ roots: [WorkspaceToolInstructions.Project]) async -> [JSONValue] {
        var projects: [JSONValue] = []
        for root in roots {
            var entry: [String: JSONValue] = [
                "project": .string(root.name), "path": .string(WorkspaceEnvironment.path(of: root.path)),
            ]
            if let branch = try? await deleter.git.status(in: root.path).branch { entry["branch"] = .string(branch) }
            projects.append(.object(entry))
        }
        return projects
    }

    /// What `workspace_info` says of a workspace of several repositories: the projects its agent may change, each with
    /// its worktree, base and the branch checked out there, and the others at their original folders, read-only.
    private func groupFacts(of group: WorkspaceGroup, in project: ToolProject) async -> [String: JSONValue] {
        var own: [JSONValue] = []
        for member in group.members {
            let key = PathKey.normalized(member.worktree)
            let listed = await lists.current(of: member.project)?.entries.first {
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
    private func fullSetupFacts(of workspace: ToolWorkspace, in project: ToolProject, told: WorkspaceInfoFacts?) async
        -> [String: JSONValue]?
    {
        let known =
            told == nil
            ? flows.macSettings?.preferences(of: project.root) : await preferences.entry(for: project.root)
        guard let known, let command = await maker.settings(of: project.root, preferences: known).fullSetup else {
            return nil
        }
        var object: [String: JSONValue] = ["command": .string(command)]
        if let run = await runLog.load().workspaces[workspace.key]?.fullSetup {
            object["last_run"] = .object(WorkspaceSettingsWords.setupRun(run))
        }
        if await runningNow().at(workspace.key) == .fullSetup { object["now"] = "running" }
        return object
    }

    /// The synced files of `workspace` a side could not read, each with its side, absolute path and why, or why none
    /// were compared; nothing for a workspace that does not sync them, or one whose files were all read.
    private func syncedFilesFacts(of workspace: ToolWorkspace) async -> [String: JSONValue] {
        switch await deleter.agentFiles.summary(of: workspace.path) {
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

    /// What one call of `list_workspaces` or `workspace_status` reads once: what this Mac's window shows, what runs and
    /// the last runs.
    private struct Shown {
        /// What this Mac's window shows of the project's workspaces; `nil` for the agent's own call to `/mcp`.
        var rows: WorkspaceRowsFacts?
        var now: RunningNow
        var runs: WorkspaceRuns
    }

    private func shown(_ rows: WorkspaceRowsFacts?) async -> Shown {
        Shown(rows: rows, now: await runningNow(), runs: await runLog.load())
    }

    /// `list_workspaces`: the caller's workspace, its parent, its children and their siblings, in the order of the
    /// window's sidebar when it tells it.
    private func listWorkspaces(
        for workspace: ToolWorkspace,
        in project: ToolProject,
        agentID: String,
        rows: WorkspaceRowsFacts?
    ) async -> AgentToolAnswer {
        let shown = await shown(rows)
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
            var object = await facts(of: listedWorkspace, in: project, for: agentID, shown: shown)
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
        rows: WorkspaceRowsFacts?
    ) async -> AgentToolAnswer {
        guard let name = arguments["workspace"]?.stringValue?.trimming(.whitespaces), !name.isEmpty
        else { return AgentToolAnswer(text: WorkspaceToolAction.requiredName, isError: true) }
        if project.workspaces(named: name).isEmpty, let creating = creating(name, in: project, rows: rows) {
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: creating))
        }
        let workspace: ToolWorkspace
        switch WorkspaceToolAction.lookUp(name, in: project.places) {
        case .success(let found): workspace = found
        case .failure(let refusal): return AgentToolAnswer(text: refusal.message, isError: true)
        }
        var object = await facts(of: workspace, in: project, for: agentID, shown: await shown(rows), withDiff: true)
        if !workspace.isMain { object["parent"] = .string(project.parent(of: workspace).name) }
        return AgentToolAnswer(text: BacklogToolAnswers.text(of: .object(object)))
    }

    /// What `workspace_status` says of the workspace `name` while it is being made: one the window creates when it
    /// tells its rows, else one the engine's agents asked for; `nil` for none.
    private func creating(_ name: String, in project: ToolProject, rows: WorkspaceRowsFacts?) -> JSONValue? {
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
        guard childStarts.reserved.contains(named) || childStarts.made[named] != nil else { return nil }
        return WorkspaceToolFacts.creating(name, createdBy: .agent, copiedFiles: nil)
    }

    /// Why a workspace tool does not act.
    typealias WorkspaceRefusal = WorkspaceToolRefusal

    /// What the engine knows of a workspace: branch, task, who made it, its agent and when its usage limit starts over,
    /// commits, changes, setup and full setup, whether it is merged and, once its work ended, its agent's last report;
    /// shown to the agent that created the workspace, the report counts as given to it.
    ///
    /// What this Mac's window shows of a workspace it lists goes first: what its row says, the agents of its tabs, its
    /// setup strips and Review's merged mark.
    private func facts(
        of workspace: ToolWorkspace,
        in project: ToolProject,
        for agentID: String,
        shown: Shown,
        withDiff: Bool = false
    ) async -> [String: JSONValue] {
        let row = shown.rows?.row(at: workspace.key)
        let status: AgentStatus? = if let row { row.agent } else { agentStatus(in: workspace, of: project) }
        let agent = WorkspaceToolFacts.agentState(status)
        var object: [String: JSONValue] = [
            "workspace": .string(workspace.name),
            "path": .string(WorkspaceEnvironment.path(of: workspace.path)),
            "created_by": .string(workspace.createdBy.rawValue),
            "agent": .string(agent),
            "agent_status": .string(row?.note ?? agent),
        ]
        let detail = if let row { row.agentDetail } else { agentDetail(in: workspace, of: project) }
        if let detail, !detail.isEmpty { object["agent_detail"] = .string(detail) }
        object.merge(setupFacts(of: workspace, row: row, shown: shown)) { _, setup in setup }
        if let branch = workspace.branch { object["branch"] = .string(branch) }
        if let task = workspace.task { object["task"] = .string(task) }
        if let ports = workspace.ports { object["ports"] = .string(ports.label) }
        if let resetsAt = status?.limitResetsAt { object["resets_at"] = WorkspaceToolFacts.time(resetsAt) }
        let read = await gitFacts(of: workspace, in: project, withDiff: withDiff)
        object.merge(read.object) { _, read in read }
        object["merged"] = .bool(row?.merged ?? read.merged)
        if let changes = read.changes {
            object["diff"] = .string(
                WorkspaceToolFacts.diff(
                    files: changes.count,
                    additions: changes.reduce(0) { $0 + ($1.additions ?? 0) },
                    deletions: changes.reduce(0) { $0 + ($1.deletions ?? 0) }
                )
            )
        }
        // Last: only a workspace an agent created has reports.
        if workspace.createdBy == .agent,
            let report = readReport(ofWorkspace: workspace.path.path(percentEncoded: false), by: agentID)
        {
            object["result"] = WorkspaceToolFacts.result(report)
        }
        return object
    }

    /// What git reads of a workspace for `list_workspaces` and `workspace_status`.
    private struct GitFacts {
        /// Its commits ahead, uncommitted files and projects, as the answers write them.
        var object: [String: JSONValue] = [:]
        var merged = false
        /// Its changes, read only for `workspace_status`.
        var changes: [DiffStat]?
    }

    /// Reads the counts of `workspace`, of each of its projects in a folder or a workspace of several repositories,
    /// whether it is merged and, with `withDiff`, its changes: a group's and a folder's are their projects' together.
    private func gitFacts(of workspace: ToolWorkspace, in project: ToolProject, withDiff: Bool) async -> GitFacts {
        var read = GitFacts()
        if let roots = project.rootProjects, workspace.isMain {
            let projects = await mainProjectCounts(roots, withDiff: withDiff)
            read.object["projects"] = .array(projects.map(\.json))
            if withDiff { read.changes = projects.compactMap(\.changes).flatMap(\.self) }
            guard project.rootIsRepository else { return read }
            if let uncommitted = await counts(of: workspace, in: project).uncommitted {
                read.object["uncommitted_files"] = .number(Double(uncommitted))
            }
        } else if let group = workspace.group {
            let projects = await groupCounts(of: group, withDiff: withDiff)
            read.object["projects"] = .array(projects.map(\.json))
            read.merged = !projects.isEmpty && projects.allSatisfy(\.merged)
            if withDiff { read.changes = projects.compactMap(\.changes).flatMap(\.self) }
        } else {
            let counts = await counts(of: workspace, in: project)
            if !workspace.isMain, let ahead = counts.ahead { read.object["commits_ahead"] = .number(Double(ahead)) }
            if let uncommitted = counts.uncommitted { read.object["uncommitted_files"] = .number(Double(uncommitted)) }
            read.merged = counts.merged
            if withDiff { read.changes = await diff(of: workspace, in: project) }
        }
        return read
    }

    /// `setup`, `setup_error` and `full_setup` of `workspace`: as the window's row shows them, else by what waits for
    /// the user and runs now and by the last runs, a workspace of several repositories by its projects'.
    private func setupFacts(of workspace: ToolWorkspace, row: WorkspaceRowsFacts.Row?, shown: Shown)
        -> [String: JSONValue]
    {
        var object: [String: JSONValue] = [:]
        if let row {
            object["setup"] = .string(row.setup.rawValue)
            if let error = row.setupError { object["setup_error"] = .string(error) }
            if let full = row.fullSetup { object["full_setup"] = .string(full.rawValue) }
            return object
        }
        let keys = workspace.group.map { $0.members.map { PathKey.normalized($0.worktree) } } ?? [workspace.key]
        let ended = keys.compactMap { shown.runs.workspaces[$0]?.setup }
        let worst = Self.worstEnd.lazy.compactMap { setup in
            ended.first { WorkspaceToolFacts.Setup(endOf: $0) == setup }.map { (setup, $0) }
        }.first
        let running = runningSetups()
        let setup: WorkspaceToolFacts.Setup =
            if keys.contains(where: { childStarts.waiting[$0] != nil }) || childStarts.waiting[workspace.key] != nil {
                .waitingForApproval
            } else if keys.contains(where: { running[$0]?.isFull == false }) {
                .running
            } else {
                worst?.0 ?? .ok
            }
        object["setup"] = .string(setup.rawValue)
        if setup == .failed, let run = worst?.1 {
            object["setup_error"] = .string(WorkspaceToolFacts.lastLines(of: run.output))
        }
        let full: WorkspaceToolFacts.FullSetup? =
            shown.now.byPath[workspace.key] == .fullSetup
            ? .running
            : shown.runs.workspaces[workspace.key]?.fullSetup.flatMap(WorkspaceToolFacts.FullSetup.init(endOf:))
        if let full { object["full_setup"] = .string(full.rawValue) }
        return object
    }

    /// How the last setups of a workspace's projects ended, the one that tells the most first.
    private static let worstEnd: [WorkspaceToolFacts.Setup] = [.failed, .stopped, .skipped, .ok]

    /// The status the agents placed in the workspace's folders roll up to; `nil` when none of them runs.
    func agentStatus(in workspace: ToolWorkspace, of project: ToolProject) -> AgentStatus? {
        let turns = runningTurns(in: workspace, of: project)
        return turns.isEmpty ? nil : AgentStatus.rollup(turns.map(\.displayStatus))
    }

    /// What the agent placed in the workspace whose status the others roll up to asks while it needs the user, else
    /// what it does; `nil` when none runs or it tells nothing.
    private func agentDetail(in workspace: ToolWorkspace, of project: ToolProject) -> String? {
        let turns = runningTurns(in: workspace, of: project)
        let worst = AgentStatus.rollup(turns.map(\.displayStatus))
        guard let turn = turns.first(where: { $0.displayStatus.category == worst.category }) else { return nil }
        return turn.displayStatus == .needsYou ? turn.ask?.line : turn.statusDetail
    }

    /// The turns of the agents placed in the workspace's folders, by their panes; none when none of them runs: an agent
    /// that exited with code 0 shows an idle dot, yet nothing runs.
    private func runningTurns(in workspace: ToolWorkspace, of project: ToolProject) -> [AgentTurn] {
        let root = PathKey.normalized(project.root)
        let placed = places.all().sorted { $0.key < $1.key }.compactMap { agentID, place -> AgentTurn? in
            let folder = URL(filePath: place.folder, directoryHint: .isDirectory)
            guard PathKey.normalized(URL(filePath: place.project, directoryHint: .isDirectory)) == root,
                project.workspace(holding: folder).key == workspace.key, let entry = turns[agentID], entry.isAgentPane
            else { return nil }
            return entry.turn
        }
        return placed.contains { $0.exit == nil } ? placed : []
    }

    /// What git reads of a worktree: its commits outside where it merges, its uncommitted files, whether it is merged.
    private struct Counts {
        var ahead: Int?
        var uncommitted: Int?
        var merged = false
    }

    /// Reads the counts of a worktree of the project's repository; what git cannot read stays unknown.
    private func counts(of workspace: ToolWorkspace, in project: ToolProject) async -> Counts {
        var counts = Counts()
        let nested = project.listed?.nestedByCopy.first { PathKey.normalized($0.key) == workspace.key }?.value ?? []
        if let status = try? await deleter.git.status(in: workspace.path) {
            counts.uncommitted = status.excluding(nested: nested).changes.count
        }
        guard !workspace.isMain, let branch = workspace.branch, let target = await mergeTarget(of: workspace, project)
        else { return counts }
        let git = deleter.git
        guard let hold = try? await ParentHold.read(of: branch, in: target, root: project.root, git: git) else {
            return counts
        }
        counts.ahead = hold.missing
        // A branch with no commit of its own since it was made holds nothing to merge: it is not merged.
        var ownWork = hold.missing > 0
        if !ownWork {
            ownWork =
                (try? await ParentHold.hasOwnCommits(branch, besides: target, root: project.root, git: git)) == true
        }
        counts.merged = hold.holdsAll && ownWork
        return counts
    }

    /// The branch a worktree of the project merges into, by the window's rule over the worktrees and markers; `nil`
    /// when they cannot be read.
    private func mergeTarget(of workspace: ToolWorkspace, _ project: ToolProject) async -> String? {
        guard let layout = project.layout else { return nil }
        let request = WorkspaceDeleteRequest(
            project: project.root,
            layout: layout,
            workspace: workspace.path,
            caller: "",
            told: Self.told(name: workspace.name, preferences: ProjectPreferences(root: project.root))
        )
        return try? await deleter.destination(of: request).target.branch
    }

    /// A worktree's changes: the main checkout's uncommitted ones, another's against where it merges; `nil` when they
    /// cannot be read.
    private func diff(of workspace: ToolWorkspace, in project: ToolProject) async -> [DiffStat]? {
        guard !workspace.isMain else {
            return try? await deleter.git.numstat(.workingTree, paths: [], in: workspace.path)
        }
        guard let target = await mergeTarget(of: workspace, project) else { return nil }
        return try? await deleter.git.numstat(.sinceMergeBase(base: target), paths: [], in: workspace.path)
    }

    /// One project of the main checkout of a folder of several repositories, or of a workspace of several, as
    /// `list_workspaces` and `workspace_status` give it.
    private struct ProjectCounts {
        var json: JSONValue
        var merged = false
        /// Its changes, as ``diff(of:in:)`` reads them; `nil` when not read.
        var changes: [DiffStat]?
    }

    /// What `list_workspaces` and `workspace_status` say of each project of the main checkout of a folder of several
    /// repositories: its name, branch and uncommitted files, with its uncommitted changes when `withDiff`.
    private func mainProjectCounts(_ roots: [WorkspaceToolInstructions.Project], withDiff: Bool) async
        -> [ProjectCounts]
    {
        var counts: [ProjectCounts] = []
        for root in roots {
            var object: [String: JSONValue] = ["project": .string(root.name)]
            if let status = try? await deleter.git.status(in: root.path) {
                if let branch = status.branch { object["branch"] = .string(branch) }
                object["uncommitted_files"] = .number(Double(status.changes.count))
            }
            var project = ProjectCounts(json: .object(object))
            if withDiff { project.changes = try? await deleter.git.numstat(.workingTree, paths: [], in: root.path) }
            counts.append(project)
        }
        return counts
    }

    /// What `list_workspaces` and `workspace_status` say of each project of a workspace of several repositories: its
    /// name, branch, commits ahead and uncommitted files, with its changes when `withDiff`.
    private func groupCounts(of group: WorkspaceGroup, withDiff: Bool) async -> [ProjectCounts] {
        var counts: [ProjectCounts] = []
        for member in group.members {
            var project = ProjectCounts(
                json: ["project": .string(member.project.lastPathComponent), "branch": .string(group.branch)]
            )
            let memberProject = await toolProject(
                of: AgentWorkspace(project: member.project.path(percentEncoded: false), folder: "")
            )
            let key = PathKey.normalized(member.worktree)
            if let entry = memberProject.listed?.entries.first(where: { PathKey.normalized($0.worktree.path) == key }) {
                let worktree = ToolWorkspace(
                    name: group.name,
                    path: entry.worktree.path,
                    isMain: false,
                    branch: entry.worktree.branch,
                    entry: entry
                )
                var object: [String: JSONValue] = [
                    "project": .string(member.project.lastPathComponent),
                    "branch": .string(entry.worktree.branch ?? group.branch),
                ]
                let read = await self.counts(of: worktree, in: memberProject)
                if let ahead = read.ahead { object["commits_ahead"] = .number(Double(ahead)) }
                if let uncommitted = read.uncommitted { object["uncommitted_files"] = .number(Double(uncommitted)) }
                project.json = .object(object)
                project.merged = read.merged
                if withDiff { project.changes = await diff(of: worktree, in: memberProject) }
            }
            counts.append(project)
        }
        return counts
    }

    /// What a Delete or a check of a workspace is told when no client tells it: its name, the project's preferences
    /// and the branch as Settings say by default.
    static func told(name: String, preferences: ProjectPreferences) -> DeleteTold {
        DeleteTold(
            name: name,
            toolName: name,
            mergedTip: nil,
            agentFilesBaseName: nil,
            preferences: preferences,
            branchChoice: .ifMerged
        )
    }
}
