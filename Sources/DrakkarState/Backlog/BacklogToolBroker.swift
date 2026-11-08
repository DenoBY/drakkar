import DrakkarModel
import DrakkarServices
import Foundation

/// Answers the backlog tools of Drakkar's MCP server (`BacklogMCPTools`).
///
/// The caller is only the pane named by `X-Drakkar-Agent` (``AppStore/toolCaller(ofAgent:)``); an unknown or retired
/// pane gets an error result. The backlog is that pane's project's (``ProjectStore/rootBacklog``); the agent of Scratch
/// names any project on Drakkar's list, open or not, and works in none, so it can't take a task. Taking a
/// task links it to the caller's workspace, or to its pane in the main checkout; Done from the main checkout
/// records the HEAD there. Every change is written to disk before the answer. Nothing else runs git (SEC-5).
@MainActor
final class BacklogToolBroker {
    weak var app: AppStore?

    init(app: AppStore) {
        self.app = app
    }

    /// Where the calling agent runs, and the backlog it asks about.
    private struct Caller {
        /// Where a project's agent works; `nil` in Scratch.
        struct Seat {
            let workspace: WorkspaceModel
            let tab: TabModel
            let pane: PaneModel
        }

        /// The backlog's project; `nil` while it is closed, for the agent of Scratch.
        let project: ProjectStore?
        let projectName: String
        let root: URL
        let seat: Seat?
        let agent: AgentKind
        let backlog: BacklogStore
    }

    /// Runs backlog tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        let unknown = MCPToolResult.error("Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools.")
        let caller: Caller
        switch await findCaller(arguments, agentID: agentID) {
        case .success(let found?): caller = found
        case .success(nil): return unknown
        case .failure(let refusal): return .error(refusal.message)
        }
        switch tool {
        case BacklogMCPTools.backlogList: return list(arguments, for: caller)
        case BacklogMCPTools.backlogGet: return get(arguments, for: caller)
        case BacklogMCPTools.backlogAdd: return await add(arguments, for: caller)
        case BacklogMCPTools.backlogUpdate: return await update(arguments, for: caller)
        case BacklogMCPTools.backlogDelete: return await delete(arguments, for: caller)
        default: return .error("Drakkar has no tool \(tool).")
        }
    }

    private func findCaller(_ arguments: [String: JSONValue], agentID: String) async
        -> Result<Caller?, ToolProjectRefusal>
    {
        guard let app else { return .success(nil) }
        let named = arguments[BacklogMCPTools.backlogOfKey]
        switch app.toolCaller(ofAgent: agentID) {
        case .project:
            guard named == nil else {
                return .failure(
                    ToolProjectRefusal(
                        message: "You, the agent, work with this project's backlog only: leave out "
                            + "`\(BacklogMCPTools.backlogOfKey)`. Other projects' backlogs are for Scratch."
                    )
                )
            }
            return .success(await callerInProject(agentID))
        case .scratch(let pane):
            guard let reference = named?.stringValue, !reference.isEmpty else {
                let message =
                    "Name the project in `\(BacklogMCPTools.backlogOfKey)`: you, the agent, are in Scratch, away from "
                    + "projects. \(app.listedProjectsLine)"
                return .failure(ToolProjectRefusal(message: message))
            }
            switch app.listedProject(reference) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let project): return .success(await callerInScratch(pane, on: project))
            }
        case nil:
            return .success(nil)
        }
    }

    private func callerInProject(_ agentID: String) async -> Caller? {
        guard let app, let first = app.place(ofAgent: agentID), first.pane.retirement == nil,
            let backlog = first.project.rootBacklog
        else { return nil }
        await backlog.load()
        // Re-check after await: the tab may have closed, or the pane retired or moved, meanwhile.
        guard let place = app.place(ofAgent: agentID), place.pane.retirement == nil,
            place.project.rootBacklog === backlog
        else { return nil }
        let seat = Caller.Seat(workspace: place.project.workspace(of: place.tab), tab: place.tab, pane: place.pane)
        return Caller(
            project: place.project,
            projectName: place.project.project.name,
            root: (place.project.owner ?? place.project).project.root,
            seat: seat,
            agent: place.pane.kind,
            backlog: backlog
        )
    }

    private func callerInScratch(_ pane: PaneModel, on project: Project) async -> Caller? {
        guard let app else { return nil }
        let backlog = app.backlog(atRoot: project.root)
        await backlog.load()
        // Re-check after await: a new session may have replaced the pane meanwhile.
        guard app.scratch.pane === pane else { return nil }
        return Caller(
            project: app.project(at: project.root),
            projectName: project.name,
            root: project.root,
            seat: nil,
            agent: pane.kind,
            backlog: backlog
        )
    }

    // MARK: - Reading

    private func list(_ arguments: [String: JSONValue], for caller: Caller) -> MCPToolResult {
        let filter: BacklogToolArguments.Filter
        switch BacklogToolArguments.filter(arguments) {
        case .success(let read): filter = read
        case .failure(let error): return .error(error.message)
        }
        let tasks = caller.backlog.tasks.filter(filter.admits).map { json(of: $0, for: caller, withBody: false) }
        return MCPToolResult(
            text: AgentWorkspaceBroker.text(of: [
                "project": .string(caller.projectName), "tasks": .array(tasks),
            ])
        )
    }

    private func get(_ arguments: [String: JSONValue], for caller: Caller) -> MCPToolResult {
        let number: Int
        switch BacklogToolArguments.number(arguments) {
        case .success(let read): number = read
        case .failure(let error): return .error(error.message)
        }
        guard let task = caller.backlog.task(number) else { return .error(Self.message(.noTask(number))) }
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: json(of: task, for: caller, withBody: true)))
    }

    /// A task as the tools show it: `where` names the workspace by its tools name, or `main`.
    private func json(of task: BacklogTask, for caller: Caller, withBody: Bool) -> JSONValue {
        var object: [String: JSONValue] = [
            "number": .number(Double(task.number)),
            "title": .string(task.title),
            "status": .string(BacklogMCPTools.name(of: task.status)),
        ]
        if let label = task.label { object["label"] = .string(label.rawValue) }
        if !task.projects.isEmpty { object["projects"] = .array(task.projects.map(JSONValue.string)) }
        if withBody, !task.body.isEmpty { object["body"] = .string(task.body) }
        if let commit = task.commit { object["commit"] = .string(commit) }
        switch task.link {
        case .workspace(let workspace)?:
            let listed = caller.project?.workspaces.first { PathKey.normalized($0.path) == workspace.path }
            let name = listed.flatMap { caller.project?.toolName(of: $0) }
            object["where"] = .string(name ?? URL(filePath: workspace.path).lastPathComponent)
            if let branch = workspace.branch { object["branch"] = .string(branch) }
        case .mainSession?:
            object["where"] = .string(ProjectStore.mainToolName)
        case nil:
            break
        }
        return .object(object)
    }

    // MARK: - Changes

    private func add(_ arguments: [String: JSONValue], for caller: Caller) async -> MCPToolResult {
        let addition: BacklogToolArguments.Addition
        switch BacklogToolArguments.addition(arguments) {
        case .success(let read): addition = read
        case .failure(let error): return .error(error.message)
        }
        let projects: [String]
        switch Self.projects(addition.projects, for: caller) {
        case .success(let named): projects = named
        case .failure(let refusal): return .error(refusal.message)
        }
        do throws(BacklogError) {
            let task = try caller.backlog.add(
                title: addition.title,
                body: addition.body,
                label: addition.label,
                projects: projects
            )
            tell(.added, of: [BacklogNotice.Item(task: task)], by: caller)
            await caller.backlog.flush()
            return MCPToolResult(
                text: "Added task #\(task.number) to the top of Todo.\n"
                    + AgentWorkspaceBroker.text(of: json(of: task, for: caller, withBody: false))
            )
        } catch {
            return .error(Self.message(error))
        }
    }

    private func update(_ arguments: [String: JSONValue], for caller: Caller) async -> MCPToolResult {
        let update: BacklogToolArguments.Update
        switch BacklogToolArguments.update(arguments) {
        case .success(let read): update = read
        case .failure(let error): return .error(error.message)
        }
        let backlog = caller.backlog
        guard backlog.task(update.number) != nil else { return .error(Self.message(.noTask(update.number))) }
        var projects: [String]?
        if let asked = update.projects {
            switch Self.projects(asked, for: caller) {
            case .success(let named): projects = named
            case .failure(let refusal): return .error(refusal.message)
            }
        }
        if update.status == .inProgress, caller.seat == nil {
            return .error(
                "You, the agent, are in Scratch and work in no project, so a task can't go in progress with you. "
                    + "An agent in that project can take it."
            )
        }
        // Read before any change: the call changes all it asks for or nothing.
        let head = update.status == .done ? await self.head(of: caller) : nil
        // Read after the await: the user may have put the task in Done meanwhile.
        let wasDone = backlog.task(update.number)?.status == .done
        let link = self.link(of: caller)
        let change = AgentChange(update: update, projects: projects, link: link, head: head)
        do throws(BacklogError) {
            try backlog.changeAll { backlog, now, listed throws(BacklogError) in
                try change.apply(to: &backlog, at: now, listed: listed)
            }
        } catch {
            return .error(Self.message(error))
        }
        if update.status == .done, !wasDone, let done = backlog.task(update.number) {
            tell(.done, of: [BacklogNotice.Item(task: done)], by: caller)
        }
        await backlog.flush()
        guard let task = backlog.task(update.number) else { return .error(Self.message(.noTask(update.number))) }
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: json(of: task, for: caller, withBody: false)))
    }

    /// Deletes a task as the user's Delete does: the notice's Undo puts it back where it was.
    private func delete(_ arguments: [String: JSONValue], for caller: Caller) async -> MCPToolResult {
        let number: Int
        switch BacklogToolArguments.number(arguments) {
        case .success(let read): number = read
        case .failure(let error): return .error(error.message)
        }
        let removed: (task: BacklogTask, index: Int)
        do throws(BacklogError) {
            removed = try caller.backlog.delete(number)
        } catch {
            return .error(Self.message(error))
        }
        tell(.deleted, of: [BacklogNotice.Item(task: removed.task, index: removed.index)], by: caller)
        await caller.backlog.flush()
        return MCPToolResult(text: "Deleted task #\(number) \"\(removed.task.title)\".")
    }

    /// Tells the user what the caller did to the backlog.
    private func tell(_ change: BacklogNotice.Change, of items: [BacklogNotice.Item], by caller: Caller) {
        if let seat = caller.seat, let project = caller.project {
            app?.noteBacklog(change, of: items, by: seat.tab, in: project)
        } else {
            app?.noteBacklogFromScratch(change, of: items, agent: caller.agent, root: caller.root)
        }
    }

    /// Where a task the caller takes is linked: its workspace, or its pane in the main checkout.
    private func link(of caller: Caller) -> BacklogLink? {
        guard let seat = caller.seat, let project = caller.project else { return nil }
        return seat.workspace.isMain ? project.backlogLink(of: seat.pane) : project.backlogLink(of: seat.workspace)
    }

    /// What `backlog_update` changes, read before the change.
    private struct AgentChange {
        let update: BacklogToolArguments.Update
        let projects: [String]?
        /// Where the caller works: the task goes in progress there; `nil` in Scratch, which takes none.
        let link: BacklogLink?
        /// The main checkout's HEAD, for Done there.
        let head: String?

        /// Moves the task as an agent does, then changes its title, description, label and projects.
        func apply(to backlog: inout Backlog, at now: Date, listed: (String) -> Bool) throws(BacklogError) {
            let number = update.number
            guard let current = backlog.task(number) else { throw .noTask(number) }
            if let status = update.status, status != current.status || status == .inProgress {
                switch status {
                case .inProgress:
                    guard let link else { throw .notByHand }
                    try backlog.take(number, link: link, listed: listed)
                case .done: try backlog.finish(number, commit: head, listed: listed, at: now)
                case .todo: try backlog.move(number, to: .todo, listed: listed, at: now)
                }
            }
            if update.title != nil || update.body != nil {
                try backlog.edit(number, title: update.title ?? current.title, body: update.body ?? current.body)
            }
            if let label = update.label { try backlog.setLabel(label, of: number) }
            if let projects { try backlog.setProjects(projects, of: number) }
        }
    }

    /// The commit checked out in the caller's main checkout, `nil` when git cannot tell and anywhere else.
    private func head(of caller: Caller) async -> String? {
        guard let seat = caller.seat, seat.workspace.isMain, let project = caller.project else { return nil }
        return try? await project.services.git.status(in: seat.workspace.path).head
    }

    /// Why the projects a task names cannot be its projects.
    struct ProjectsRefusal: Error {
        let message: String
    }

    /// The projects `names` names, in the caller's backlog; a closed project can't check them.
    private static func projects(_ names: [String], for caller: Caller) -> Result<[String], ProjectsRefusal> {
        guard !names.isEmpty else { return .success([]) }
        guard let project = caller.project else {
            let why = "\(caller.projectName) isn't open in Drakkar, so `projects` can't be checked: leave it out."
            return .failure(ProjectsRefusal(message: why))
        }
        return projects(names, in: project)
    }

    /// The projects `names` names, as the folder of several repositories spells them; refused in a project of
    /// one repository, or for a name the folder has no project of.
    static func projects(_ names: [String], in project: ProjectStore) -> Result<[String], ProjectsRefusal> {
        guard !names.isEmpty else { return .success([]) }
        guard project.repository.isMultiRepo else {
            return .failure(ProjectsRefusal(message: "`projects` is only for a project of several repositories."))
        }
        let known = project.repository.projects.filter { !$0.isRoot }.map(\.name)
        var named: Set<String> = []
        for name in names {
            guard let found = known.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
                let list = WorkspaceTaskArguments.list(known)
                return .failure(ProjectsRefusal(message: "\(name) is no project here; the projects are \(list)."))
            }
            named.insert(found)
        }
        return .success(known.filter(named.contains))
    }

    /// One sentence for the agent on why a change was refused.
    static func message(_ error: BacklogError) -> String {
        switch error {
        case .noTask(let number):
            "The backlog has no task #\(number); backlog_list shows the tasks."
        case .emptyTitle:
            "A task needs a title."
        case .notByHand:
            "A task goes in progress only where an agent works on it."
        case .heldByWorkspace(let workspace):
            "The task is in progress in workspace \(URL(filePath: workspace.path).lastPathComponent)"
                + (workspace.branch.map { " (branch \($0))" } ?? "")
                + ": it leaves In progress only when that workspace is merged into main (Done) or deleted (Todo)."
        case .notLoaded:
            "Drakkar is still reading the backlog. Try again in a moment."
        }
    }
}

extension AgentWorkspaceBroker {
    /// Why `create_workspaces` refuses the backlog tasks its tasks name: a number with no task, a task in progress
    /// in another workspace, or one named twice; `nil` when every one can go in progress.
    func backlogRefusal(of tasks: [WorkspaceTaskArguments], in project: ProjectStore) async -> String? {
        let numbers = tasks.compactMap(\.backlogTask)
        guard !numbers.isEmpty else { return nil }
        guard let backlog = project.rootBacklog else { return BacklogToolBroker.message(.notLoaded) }
        await backlog.load()
        var seen: Set<Int> = []
        for number in numbers {
            guard seen.insert(number).inserted else { return "Task #\(number) is named by two tasks; give it to one." }
            guard let task = backlog.task(number) else { return BacklogToolBroker.message(.noTask(number)) }
            if backlog.isHeld(task), let workspace = task.link?.workspace {
                return BacklogToolBroker.message(.heldByWorkspace(workspace))
            }
        }
        return nil
    }
}
