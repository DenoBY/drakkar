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
        let pane: PaneModel
        let backlog: BacklogStore
    }

    /// Runs backlog tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: LSPAny], agentID: String) async -> MCPToolResult {
        guard let app, let place = app.place(ofAgent: agentID), place.pane.retirement == nil,
            let backlog = place.project.rootBacklog
        else {
            return .error("Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools.")
        }
        await backlog.load()
        // Re-check after await: the tab may have closed meanwhile.
        guard app.place(ofAgent: agentID) != nil else {
            return .error("Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools.")
        }
        let caller = Caller(
            project: place.project,
            workspace: place.project.workspace(of: place.tab),
            pane: place.pane,
            backlog: backlog
        )
        switch tool {
        case BacklogMCPTools.backlogList: return list(arguments, for: caller)
        case BacklogMCPTools.backlogGet: return get(arguments, for: caller)
        case BacklogMCPTools.backlogAdd: return await add(arguments, for: caller)
        case BacklogMCPTools.backlogUpdate: return await update(arguments, for: caller)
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
        guard let before = backlog.task(update.number) else { return .error(Self.message(.noTask(update.number))) }
        var projects: [String]?
        if let asked = update.projects {
            switch Self.projects(asked, in: caller.project) {
            case .success(let named): projects = named
            case .failure(let refusal): return .error(refusal.message)
            }
        }
        // Read before any change: a refused status leaves the other fields as they were too.
        let head = update.status == .done && caller.workspace.isMain ? await self.head(of: caller) : nil
        do throws(BacklogError) {
            if let status = update.status, status != before.status || status == .inProgress {
                try change(update.number, to: status, head: head, for: caller)
            }
            try Self.applyFields(of: update, projects: projects, to: backlog)
        } catch {
            await backlog.flush()
            return .error(Self.message(error))
        }
        await backlog.flush()
        guard let task = backlog.task(update.number) else { return .error(Self.message(.noTask(update.number))) }
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: json(of: task, for: caller, withBody: false)))
    }

    /// Changes the title, description, label and projects `update` gives.
    private static func applyFields(
        of update: BacklogToolArguments.Update,
        projects: [String]?,
        to backlog: BacklogStore
    ) throws(BacklogError) {
        if update.title != nil || update.body != nil, let task = backlog.task(update.number) {
            try backlog.edit(update.number, title: update.title ?? task.title, body: update.body ?? task.body)
        }
        if let label = update.label { try backlog.setLabel(label, of: update.number) }
        if let projects { try backlog.setProjects(projects, of: update.number) }
    }

    /// Moves a task as an agent does: in progress where the caller works, done with the main checkout's HEAD.
    private func change(
        _ number: Int,
        to status: BacklogStatus,
        head: String?,
        for caller: Caller
    ) throws(BacklogError) {
        let backlog = caller.backlog
        switch status {
        case .inProgress:
            let link =
                caller.workspace.isMain
                ? caller.project.backlogLink(of: caller.pane) : caller.project.backlogLink(of: caller.workspace)
            try backlog.take(number, link: link)
        case .done:
            try backlog.finish(number, commit: head)
        case .todo:
            try backlog.move(number, to: .todo)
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
    /// Why `create_workspaces` refuses the backlog tasks its tasks name: a number with no task, a task in
    /// progress in another workspace, or one named twice; `nil` when every one can go in progress.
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
