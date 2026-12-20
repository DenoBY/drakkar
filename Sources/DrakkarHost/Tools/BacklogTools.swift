import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where the agent that calls a backlog tool works, as the engine placed its pane, with what the engine knows of its
/// project; or the agent of the Scratch of this Mac's window, with what the window knows of the project it names.
struct BacklogToolCaller: Sendable {
    /// The pane.
    var agentID: String
    /// The backlog's project, the root a folder of several repositories keeps it at.
    var root: URL
    /// The project's name, as the client that placed the pane named it.
    var name: String
    /// The folder of the agent's tab; `nil` for the agent of Scratch, which works in no project.
    var folder: URL?
    /// The session the pane's agent is on, `nil` before the engine learns it.
    var session: String?
    /// The tools' name of each workspace the project lists, by normalized path.
    var workspaces: [String: String]
    /// The branch of each workspace the project lists, by normalized path.
    var branches: [String: String]
    /// The repositories of a folder of several, its own left out, in the folder's order; empty for any other project,
    /// `nil` for a project closed in the window of Scratch, which can't check them.
    var projectNames: [String]?
    /// The connection of the client that asked for the call, `nil` for an agent's own call to `/mcp`.
    var origin: String?
    /// False while the engine cannot read which workspaces the project lists, as for a project not laid out since the
    /// host started: every workspace a task is linked to then holds it.
    var listsKnown = true
    /// The workspaces the project lists on any of its machines, normalized, as the window of Scratch told them; `nil`
    /// for the engine's own lists.
    var listed: Set<String>?

    /// The normalized root the backlog is kept under.
    var project: String { PathKey.normalized(root) }

    /// True for an agent in the main checkout.
    var isMain: Bool { folder.map { PathKey.normalized($0) == project } ?? false }

    /// Where a task the caller takes is linked: its workspace, or its pane in the main checkout; `nil` in Scratch.
    var link: BacklogLink? {
        guard let folder else { return nil }
        guard !isMain else {
            // A pane is a client's UUID; one named otherwise is found by its session alone.
            return .mainSession(paneID: UUID(uuidString: agentID) ?? UUID(), sessionID: session)
        }
        let key = PathKey.normalized(folder)
        return .workspace(BacklogWorkspace(path: key, branch: branches[key]))
    }

    /// The tools' name of the workspace a task is linked to; `nil` for one the project does not list.
    func place(of task: BacklogTask) -> String? {
        task.link?.workspace.flatMap { workspaces[$0.path] }
    }

    /// What the caller did to the backlog, for the user to be told.
    func change(_ kind: BacklogAgentChange.Kind, _ items: [BacklogAgentChange.Item]) -> BacklogAgentChange {
        BacklogAgentChange(project: project, agentID: agentID, kind: kind, items: items)
    }

    /// True when the project lists the workspace at the normalized `path`, or may: it holds its task.
    func lists(_ path: String) -> Bool {
        listed?.contains(path) ?? (!listsKnown || workspaces[path] != nil)
    }

    /// The projects `names` names, as the folder of several repositories spells them, in its order.
    func projects(_ names: [String]) -> Result<[String], BacklogToolAnswers.ProjectsRefusal> {
        guard let projectNames else {
            guard names.isEmpty else {
                let why = BacklogToolAnswers.projectsUnchecked(in: name)
                return .failure(BacklogToolAnswers.ProjectsRefusal(message: why))
            }
            return .success([])
        }
        return BacklogToolAnswers.projects(names, known: projectNames)
    }
}

/// The backlog tools for the agents of a machine's projects.
///
/// Each project's backlog is changed as the engine keeps it, task by task as a client's change is, every change written
/// before the answer. Only reading the main checkout's HEAD for Done runs git.
struct BacklogTools: ToolService {
    static var names: Set<String> { BacklogMCPTools.names }

    /// The projects' preferences, which name their workspaces.
    let preferences: PreferencesStore
    /// The projects' lists of workspaces.
    let lists: WorkspaceLists
    /// The workspaces of several repositories the machine keeps.
    let groups: WorkspaceGroupStore
    /// Reads the HEAD of a main checkout an agent puts a task in Done at.
    let git: CLIGitClient
    /// The projects' backlogs.
    let files: ProjectFileStore<BacklogFile>
    /// The engine, which knows the panes and tells the clients of a change.
    let link: EngineLink

    var names: Set<String> { Self.names }

    /// Runs backlog tool `call.params.tool` for the agent placed in `call.place`, as the client `call.origin` asks
    /// (`nil` for the agent's own call to `/mcp`).
    nonisolated(nonsending) func answer(_ call: AgentToolCall) async -> AgentToolAnswer {
        let params = call.params
        guard params.arguments[BacklogMCPTools.backlogOfKey] == nil else {
            return AgentToolAnswer(text: BacklogToolAnswers.ownBacklogOnly, isError: true)
        }
        guard let engine = try? link.engine() else { return call.unknownPane }
        var caller = await backlogToolCaller(params.agentID, at: call.place, of: engine)
        // Re-check after await: the pane may have been forgotten or retired meanwhile.
        guard await engine.toolPlace(of: params.agentID) == call.place else { return call.unknownPane }
        caller.origin = call.origin
        return await answer(params.tool, params.arguments, for: caller)
    }

    /// Runs backlog tool `params.tool` for the agent of the Scratch of this Mac's window, on the backlog of the project
    /// it names, as the window that asks (`origin`) knows it.
    nonisolated(nonsending) func answerScratch(_ params: AgentToolParams, facts: BacklogToolFacts, origin: String?)
        async -> AgentToolAnswer
    {
        guard let reference = params.arguments[BacklogMCPTools.backlogOfKey]?.stringValue, !reference.isEmpty else {
            return AgentToolAnswer(text: BacklogToolAnswers.nameTheProject(among: facts.projects), isError: true)
        }
        let named: ListedProject
        switch ListedProjects.find(reference, among: facts.projects) {
        case .success(let index): named = facts.projects[index]
        case .failure(let refusal): return AgentToolAnswer(text: refusal.message, isError: true)
        }
        let open = facts.open(at: named.root)
        let caller = BacklogToolCaller(
            agentID: params.agentID,
            root: URL(filePath: named.root, directoryHint: .isDirectory),
            name: named.name,
            folder: nil,
            workspaces: open?.workspaces ?? [:],
            branches: [:],
            projectNames: open?.projectNames,
            origin: origin,
            listed: Set(open?.listed ?? [])
        )
        return await answer(params.tool, params.arguments, for: caller)
    }

    private nonisolated(nonsending) func answer(
        _ tool: String,
        _ arguments: [String: JSONValue],
        for caller: BacklogToolCaller
    ) async -> AgentToolAnswer {
        switch tool {
        case BacklogMCPTools.backlogList: return await listBacklog(arguments, for: caller)
        case BacklogMCPTools.backlogGet: return await getTask(arguments, for: caller)
        case BacklogMCPTools.backlogAdd: return await addTask(arguments, for: caller)
        case BacklogMCPTools.backlogUpdate: return await updateTask(arguments, for: caller)
        case BacklogMCPTools.backlogDelete: return await deleteTask(arguments, for: caller)
        default: return AgentToolAnswer(text: DrakkarMCPTools.noTool(tool), isError: true)
        }
    }

    /// What the engine knows of the caller's place and project now.
    private nonisolated(nonsending) func backlogToolCaller(
        _ agentID: String,
        at place: AgentWorkspace,
        of engine: HostEngine
    ) async -> BacklogToolCaller {
        let root = URL(filePath: place.project, directoryHint: .isDirectory)
        let rootKey = PathKey.normalized(root)
        let names = await preferences.entry(for: root).workspaceNames
        var workspaces: [String: String] = [:]
        var branches: [String: String] = [:]
        let listed = await lists.current(of: root)
        for entry in listed?.entries ?? [] where entry.kind.isWorkspace {
            let key = PathKey.normalized(entry.worktree.path)
            // As the window names its row: a project's worktree of a workspace of several repositories by its marker.
            workspaces[key] = WorkspaceTitle.shown(
                renamed: names[key],
                branch: entry.kind == .workspace ? entry.worktree.branch : nil,
                folderName: entry.marker?.name ?? entry.worktree.path.lastPathComponent
            )
            if let branch = entry.worktree.branch { branches[key] = branch }
        }
        // A folder of several repositories without git lists its workspaces by their records.
        for group in await groups.load() where PathKey.normalized(group.root) == rootKey {
            let key = PathKey.normalized(group.folder)
            guard workspaces[key] == nil else { continue }
            workspaces[key] = WorkspaceTitle.shown(renamed: names[key], branch: group.branch, folderName: group.name)
            branches[key] = group.branch
        }
        let nested = NestedRepositories.firstLevel(in: root).map(\.lastPathComponent).sorted()
        var caller = BacklogToolCaller(
            agentID: agentID,
            root: root,
            name: place.projectName ?? root.lastPathComponent,
            folder: URL(filePath: place.folder, directoryHint: .isDirectory),
            session: await engine.sessionID(ofPane: agentID),
            workspaces: workspaces,
            branches: branches,
            projectNames: nested
        )
        // A folder of several repositories without git lists only its records' workspaces.
        caller.listsKnown = listed != nil || (!nested.isEmpty && !NestedRepositories.holdsRepository(root))
        return caller
    }

    // MARK: - Reading

    private nonisolated(nonsending) func listBacklog(_ arguments: [String: JSONValue], for caller: BacklogToolCaller)
        async
        -> AgentToolAnswer
    {
        let filter: BacklogToolArguments.Filter
        switch BacklogToolArguments.filter(arguments) {
        case .success(let read): filter = read
        case .failure(let error): return AgentToolAnswer(text: error.message, isError: true)
        }
        let backlog = await files.content(of: caller.project).replica.backlog
        let tasks = backlog.tasks.filter(filter.admits).map {
            BacklogToolAnswers.json(of: $0, withBody: false, place: caller.place(of: $0))
        }
        let json: JSONValue = ["project": .string(caller.name), "tasks": .array(tasks)]
        return AgentToolAnswer(text: BacklogToolAnswers.text(of: json))
    }

    private nonisolated(nonsending) func getTask(_ arguments: [String: JSONValue], for caller: BacklogToolCaller) async
        -> AgentToolAnswer
    {
        let number: Int
        switch BacklogToolArguments.number(arguments) {
        case .success(let read): number = read
        case .failure(let error): return AgentToolAnswer(text: error.message, isError: true)
        }
        guard let task = await files.content(of: caller.project).replica.backlog.task(number) else {
            return Self.refusal(.noTask(number))
        }
        let json = BacklogToolAnswers.json(of: task, withBody: true, place: caller.place(of: task))
        return AgentToolAnswer(text: BacklogToolAnswers.text(of: json))
    }

    // MARK: - Changes

    private nonisolated(nonsending) func addTask(_ arguments: [String: JSONValue], for caller: BacklogToolCaller) async
        -> AgentToolAnswer
    {
        let addition: BacklogToolArguments.Addition
        switch BacklogToolArguments.addition(arguments) {
        case .success(let read): addition = read
        case .failure(let error): return AgentToolAnswer(text: error.message, isError: true)
        }
        let projects: [String]
        switch caller.projects(addition.projects) {
        case .success(let named): projects = named
        case .failure(let refusal): return AgentToolAnswer(text: refusal.message, isError: true)
        }
        let now = Date()
        let changed = await changeBacklog(of: caller) { backlog, _ throws(BacklogError) in
            try backlog.add(
                title: addition.title,
                body: addition.body,
                label: addition.label,
                projects: projects,
                at: now
            )
        }
        switch changed {
        case .success(let task):
            return AgentToolAnswer(
                text: BacklogToolAnswers.added(task, place: caller.place(of: task)),
                backlog: caller.change(.added, [BacklogAgentChange.Item(task: task)])
            )
        case .failure(let error):
            return Self.refusal(error)
        }
    }

    /// The HEAD of the main checkout an agent there puts a task in Done at; `nil` for any other update.
    private nonisolated(nonsending) func doneHead(of update: BacklogToolArguments.Update, for caller: BacklogToolCaller)
        async -> String?
    {
        guard update.status == .done, caller.isMain, let folder = caller.folder else { return nil }
        return try? await git.status(in: folder).head
    }

    private nonisolated(nonsending) func updateTask(_ arguments: [String: JSONValue], for caller: BacklogToolCaller)
        async
        -> AgentToolAnswer
    {
        let update: BacklogToolArguments.Update
        switch BacklogToolArguments.update(arguments) {
        case .success(let read): update = read
        case .failure(let error): return AgentToolAnswer(text: error.message, isError: true)
        }
        guard await files.content(of: caller.project).replica.backlog.task(update.number) != nil else {
            return Self.refusal(.noTask(update.number))
        }
        var projects: [String]?
        if let asked = update.projects {
            switch caller.projects(asked) {
            case .success(let named): projects = named
            case .failure(let refusal): return AgentToolAnswer(text: refusal.message, isError: true)
            }
        }
        if update.status == .inProgress, caller.link == nil {
            return AgentToolAnswer(text: BacklogToolAnswers.notTakenInScratch, isError: true)
        }
        // Read before any change: the call changes all it asks for or nothing.
        let head = await doneHead(of: update, for: caller)
        let change = BacklogAgentUpdate(update: update, projects: projects, link: caller.link, head: head)
        let now = Date()
        let number = update.number
        // Read in the change: the user may have put the task in Done meanwhile.
        let changed = await changeBacklog(of: caller) { backlog, listed throws(BacklogError) in
            let wasDone = backlog.task(number)?.status == .done
            try change.apply(to: &backlog, at: now, listed: listed)
            return (wasDone: wasDone, task: backlog.task(number))
        }
        switch changed {
        case .success(let done):
            guard let task = done.task else { return Self.refusal(.noTask(number)) }
            // Done is told only when the task went to Done now.
            let wentDone = update.status == .done && !done.wasDone
            let told = wentDone ? caller.change(.done, [BacklogAgentChange.Item(task: task)]) : nil
            let json = BacklogToolAnswers.json(of: task, withBody: false, place: caller.place(of: task))
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: json), backlog: told)
        case .failure(let error):
            return Self.refusal(error)
        }
    }

    /// Deletes a task as the user's Delete does: the notice's Undo puts it back where it was.
    private nonisolated(nonsending) func deleteTask(_ arguments: [String: JSONValue], for caller: BacklogToolCaller)
        async
        -> AgentToolAnswer
    {
        let number: Int
        switch BacklogToolArguments.number(arguments) {
        case .success(let read): number = read
        case .failure(let error): return AgentToolAnswer(text: error.message, isError: true)
        }
        let changed = await changeBacklog(of: caller) { backlog, listed throws(BacklogError) in
            try backlog.delete(number, listed: listed)
        }
        switch changed {
        case .success(let removed):
            return AgentToolAnswer(
                text: BacklogToolAnswers.deleted(removed.task),
                backlog: caller.change(.deleted, [BacklogAgentChange.Item(task: removed.task, index: removed.index)])
            )
        case .failure(let error):
            return Self.refusal(error)
        }
    }

    /// Changes the backlog of the caller's project by `body`, all or nothing, writes it and tells the clients.
    ///
    /// - Parameters:
    ///   - caller: The agent that changes it.
    ///   - body: Changes a copy of the backlog; it gets which workspaces the project lists.
    /// - Returns: What `body` returned, or its refusal: nothing changed then.
    private nonisolated(nonsending) func changeBacklog<Value: Sendable>(
        of caller: BacklogToolCaller,
        _ body: @escaping @Sendable (inout Backlog, (String) -> Bool) throws(BacklogError) -> Value
    ) async -> Result<Value, BacklogError> {
        await changeBacklog(
            of: caller.project,
            origin: caller.origin,
            kind: RPCMethod.agentTool.name,
            listed: { caller.lists($0) },
            body
        )
    }

    /// Changes the backlog kept for the normalized root `project` by `body`, all or nothing, writes it and tells the
    /// clients.
    ///
    /// - Parameters:
    ///   - project: The backlog's project.
    ///   - origin: The connection of the client that caused the change, which takes it with its answer; `nil` when no
    ///     client did.
    ///   - kind: The kind of the event the clients get.
    ///   - listed: Whether the project lists the workspace at a normalized path.
    ///   - body: Changes a copy of the backlog; it gets `listed`.
    /// - Returns: What `body` returned, or its refusal: nothing changed then.
    nonisolated(nonsending) func changeBacklog<Value: Sendable>(
        of project: String,
        origin: String?,
        kind: String,
        listed: @escaping @Sendable (String) -> Bool,
        _ body: @escaping @Sendable (inout Backlog, (String) -> Bool) throws(BacklogError) -> Value
    ) async -> Result<Value, BacklogError> {
        let outcome = Mutex<Result<Value, BacklogError>?>(nil)
        let changed = Mutex(false)
        await files.change(project) { file in
            let before = file.replica.backlog
            var after = before
            let result: Result<Value, BacklogError>
            do throws(BacklogError) {
                result = .success(try body(&after, listed))
            } catch {
                result = .failure(error)
            }
            outcome.withLock { $0 = result }
            guard case .success = result else { return file }
            let changes = BacklogChanges(from: before, to: after)
            guard !changes.changeNothing(of: before) else { return file }
            var file = file
            // A file the app wrote without its root gets it, as the app wrote it.
            file.root = project
            _ = file.replica.change(changes, now: HybridClock.millis(of: Date()))
            changed.withLock { $0 = true }
            return file
        }
        // Every other client reads it again: the one that asked takes it with its answer.
        if changed.withLock({ $0 }) {
            await (try? link.engine())?.publish(.changed(.backlog, kind: kind, origin: origin), key: project)
        }
        return outcome.withLock { $0 } ?? .failure(.notLoaded)
    }

    /// The refusal of a backlog change, as the agent reads it.
    private static func refusal(_ error: BacklogError) -> AgentToolAnswer {
        AgentToolAnswer(text: BacklogToolAnswers.message(error), isError: true)
    }
}
