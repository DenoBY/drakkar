import DrakkarCore
import DrakkarServices
import Foundation

/// Answers the backlog tools of Drakkar's MCP server (`BacklogMCPTools`).
///
/// The caller is only the pane named by `X-Drakkar-Agent` (`AppStore.place(ofAgent:)`); an unknown or retired
/// pane gets an error result. The backlog is that pane's project's (``ProjectStore/rootBacklog``). Taking a
/// task links it to the caller's workspace, or to its pane in the main checkout; Done from the main checkout
/// records the HEAD there. Every change is written to disk before the answer. Nothing else runs git (SEC-5).
@MainActor
final class BacklogToolBroker {
    weak var app: AppStore?

    init(app: AppStore) {
        self.app = app
    }

    /// Where the calling agent runs.
    private struct Caller {
        let project: ProjectStore
        let workspace: WorkspaceModel
        let tab: TabModel
        let pane: PaneModel
        let backlog: BacklogStore
    }

    /// Runs backlog tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: LSPAny], agentID: String) async -> MCPToolResult {
        let unknown = MCPToolResult.error("Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools.")
        guard let app, let first = app.place(ofAgent: agentID), first.pane.retirement == nil,
            let backlog = first.project.rootBacklog
        else { return unknown }
        await backlog.load()
        // Re-check after await: the tab may have closed, or the pane retired or moved, meanwhile.
        guard let place = app.place(ofAgent: agentID), place.pane.retirement == nil,
            place.project.rootBacklog === backlog
        else { return unknown }
        let caller = Caller(
            project: place.project,
            workspace: place.project.workspace(of: place.tab),
            tab: place.tab,
            pane: place.pane,
            backlog: backlog
        )
        switch tool {
        case BacklogMCPTools.backlogList: return list(arguments, for: caller)
        case BacklogMCPTools.backlogGet: return get(arguments, for: caller)
        case BacklogMCPTools.backlogAdd: return await add(arguments, for: caller)
        case BacklogMCPTools.backlogUpdate: return await update(arguments, for: caller)
        case BacklogMCPTools.backlogDelete: return await delete(arguments, for: caller)
        default: return .error("Drakkar has no tool \(tool).")
        }
    }

    // MARK: - Reading

    private func list(_ arguments: [String: LSPAny], for caller: Caller) -> MCPToolResult {
        let filter: BacklogToolArguments.Filter
        switch BacklogToolArguments.filter(arguments) {
        case .success(let read): filter = read
        case .failure(let error): return .error(error.message)
        }
        let tasks = caller.backlog.tasks.filter(filter.admits).map { json(of: $0, for: caller, withBody: false) }
        return MCPToolResult(
            text: AgentWorkspaceBroker.text(of: [
                "project": .string(caller.project.project.name), "tasks": .array(tasks),
            ])
        )
    }

    private func get(_ arguments: [String: LSPAny], for caller: Caller) -> MCPToolResult {
        let number: Int
        switch BacklogToolArguments.number(arguments) {
        case .success(let read): number = read
        case .failure(let error): return .error(error.message)
        }
        guard let task = caller.backlog.task(number) else { return .error(Self.message(.noTask(number))) }
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: json(of: task, for: caller, withBody: true)))
    }

    /// A task as the tools show it: `where` names the workspace by its tools name, or `main`.
    private func json(of task: BacklogTask, for caller: Caller, withBody: Bool) -> LSPAny {
        var object: [String: LSPAny] = [
            "number": .number(Double(task.number)),
            "title": .string(task.title),
            "status": .string(BacklogMCPTools.name(of: task.status)),
        ]
        if let label = task.label { object["label"] = .string(label.rawValue) }
        if !task.projects.isEmpty { object["projects"] = .array(task.projects.map(LSPAny.string)) }
        if withBody, !task.body.isEmpty { object["body"] = .string(task.body) }
        if let commit = task.commit { object["commit"] = .string(commit) }
        switch task.link {
        case .workspace(let workspace)?:
            let listed = caller.project.workspaces.first { PathKey.normalized($0.path) == workspace.path }
            object["where"] = .string(
                listed.map(caller.project.toolName(of:)) ?? URL(filePath: workspace.path).lastPathComponent
            )
            if let branch = workspace.branch { object["branch"] = .string(branch) }
        case .mainSession?:
            object["where"] = .string(ProjectStore.mainToolName)
        case nil:
            break
        }
        return .object(object)
    }

    // MARK: - Changes

    private func add(_ arguments: [String: LSPAny], for caller: Caller) async -> MCPToolResult {
        let addition: BacklogToolArguments.Addition
        switch BacklogToolArguments.addition(arguments) {
        case .success(let read): addition = read
        case .failure(let error): return .error(error.message)
        }
        let projects: [String]
        switch Self.projects(addition.projects, in: caller.project) {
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

    private func update(_ arguments: [String: LSPAny], for caller: Caller) async -> MCPToolResult {
        let update: BacklogToolArguments.Update
        switch BacklogToolArguments.update(arguments) {
        case .success(let read): update = read
        case .failure(let error): return .error(error.message)
        }
        let backlog = caller.backlog
        guard backlog.task(update.number) != nil else { return .error(Self.message(.noTask(update.number))) }
        var projects: [String]?
        if let asked = update.projects {
            switch Self.projects(asked, in: caller.project) {
            case .success(let named): projects = named
            case .failure(let refusal): return .error(refusal.message)
            }
        }
        // Read before any change: the call changes all it asks for or nothing.
        let head = update.status == .done && caller.workspace.isMain ? await self.head(of: caller) : nil
        // Re-check after await: Start agent may have begun on the task meanwhile.
        // Read after the await: the user may have put the task in Done meanwhile.
        let wasDone = backlog.task(update.number)?.status == .done
        if update.status == .inProgress, caller.project.isStartingBacklogTask(update.number) {
            return .error(Self.startingMessage(update.number))
        }
        let link =
            caller.workspace.isMain
            ? caller.project.backlogLink(of: caller.pane) : caller.project.backlogLink(of: caller.workspace)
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
    private func delete(_ arguments: [String: LSPAny], for caller: Caller) async -> MCPToolResult {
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
        app?.noteBacklog(change, of: items, by: caller.tab, in: caller.project)
    }

    /// What `backlog_update` changes, read before the change.
    private struct AgentChange {
        let update: BacklogToolArguments.Update
        let projects: [String]?
        /// Where the caller works: the task goes in progress there.
        let link: BacklogLink
        /// The main checkout's HEAD, for Done there.
        let head: String?

        /// Moves the task as an agent does, then changes its title, description, label and projects.
        func apply(to backlog: inout Backlog, at now: Date, listed: (String) -> Bool) throws(BacklogError) {
            let number = update.number
            guard let current = backlog.task(number) else { throw .noTask(number) }
            if let status = update.status, status != current.status || status == .inProgress {
                switch status {
                case .inProgress: try backlog.take(number, link: link, listed: listed)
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

    /// The commit checked out in the caller's copy, `nil` when git cannot tell.
    private func head(of caller: Caller) async -> String? {
        try? await caller.project.services.git.status(in: caller.workspace.path).head
    }

    /// Why the projects a task names cannot be its projects.
    struct ProjectsRefusal: Error {
        let message: String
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

    /// Why an agent cannot take task `number`: Start agent is making its workspace.
    static func startingMessage(_ number: Int) -> String {
        "Drakkar is creating a workspace for task #\(number) (Start agent); the task goes in progress there."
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
    /// Why `create_workspaces` refuses the backlog tasks its tasks name: a number with no task, a task Start
    /// agent is making a workspace for or in progress in another workspace, or one named twice; `nil` when
    /// every one can go in progress.
    func backlogRefusal(of tasks: [WorkspaceTaskArguments], in project: ProjectStore) async -> String? {
        let numbers = tasks.compactMap(\.backlogTask)
        guard !numbers.isEmpty else { return nil }
        guard let backlog = project.rootBacklog else { return BacklogToolBroker.message(.notLoaded) }
        await backlog.load()
        var seen: Set<Int> = []
        for number in numbers {
            guard seen.insert(number).inserted else { return "Task #\(number) is named by two tasks; give it to one." }
            guard let task = backlog.task(number) else { return BacklogToolBroker.message(.noTask(number)) }
            if project.isStartingBacklogTask(number) { return BacklogToolBroker.startingMessage(number) }
            if backlog.isHeld(task), let workspace = task.link?.workspace {
                return BacklogToolBroker.message(.heldByWorkspace(workspace))
            }
        }
        return nil
    }
}
