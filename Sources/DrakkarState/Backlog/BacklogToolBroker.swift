import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// Answers the backlog tools of Drakkar's MCP server (`BacklogMCPTools`).
///
/// The caller is only the pane named by `X-Drakkar-Agent` (``AppStore/toolCaller(ofAgent:)``); an unknown or retired
/// pane gets an error result. A project's agent works with its project's backlog, which this Mac's host keeps and
/// answers for (`agent.tool`): the window reads the backlog again and tells the user what the agent did. The agent of
/// Scratch names any project on Drakkar's list, open or not, and works in none, so it can't take a task; the window
/// answers it. Every change is written to disk before the answer. Nothing else runs git (SEC-5).
@MainActor
final class BacklogToolBroker {
    weak var app: AppStore?

    init(app: AppStore) {
        self.app = app
    }

    /// Where the agent of Scratch calls from, and the backlog it asks about.
    private struct Caller {
        /// The backlog's project; `nil` while it is closed.
        let project: ProjectStore?
        let projectName: String
        let root: URL
        let agent: AgentKind
        let backlog: BacklogStore
    }

    /// Runs backlog tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        switch app?.toolCaller(ofAgent: agentID) {
        case .project:
            guard arguments[BacklogMCPTools.backlogOfKey] == nil else {
                return .error(BacklogToolAnswers.ownBacklogOnly)
            }
            return await callInHost(tool: tool, arguments: arguments, agentID: agentID)
        case .scratch(let pane):
            return await callInScratch(tool: tool, arguments: arguments, pane: pane)
        case nil:
            return Self.unknown(agentID)
        }
    }

    /// The error of a pane Drakkar does not know.
    private static func unknown(_ agentID: String) -> MCPToolResult {
        .error("Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools.")
    }

    // MARK: - Scratch

    /// Runs the tool for the agent of Scratch in `pane`, on the backlog of the project it names.
    private func callInScratch(tool: String, arguments: [String: JSONValue], pane: PaneModel) async -> MCPToolResult {
        guard let app else { return Self.unknown(pane.agentID) }
        let named = arguments[BacklogMCPTools.backlogOfKey]
        guard let reference = named?.stringValue, !reference.isEmpty else {
            return .error(
                "Name the project in `\(BacklogMCPTools.backlogOfKey)`: you, the agent, are in Scratch, away from "
                    + "projects. \(app.listedProjectsLine)"
            )
        }
        let caller: Caller
        switch app.listedProject(reference) {
        case .failure(let refusal): return .error(refusal.message)
        case .success(let project):
            guard let found = await callerInScratch(pane, on: project) else { return Self.unknown(pane.agentID) }
            caller = found
        }
        return await run(tool, arguments, for: caller)
    }

    /// Runs the tool for the agent of Scratch on the backlog it named.
    private func run(_ tool: String, _ arguments: [String: JSONValue], for caller: Caller) async -> MCPToolResult {
        switch tool {
        case BacklogMCPTools.backlogList: return list(arguments, for: caller)
        case BacklogMCPTools.backlogGet: return get(arguments, for: caller)
        case BacklogMCPTools.backlogAdd: return await add(arguments, for: caller)
        case BacklogMCPTools.backlogUpdate: return await update(arguments, for: caller)
        case BacklogMCPTools.backlogDelete: return await delete(arguments, for: caller)
        default: return .error("Drakkar has no tool \(tool).")
        }
    }

    // MARK: - A project's agent

    /// Has this Mac's host run the tool for the project's agent in pane `agentID`, then reads the backlog again and
    /// tells the user what the agent did.
    private func callInHost(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        // A retired pane's agent is stopped with its folder going: it changes nothing.
        guard let app, let place = app.place(ofAgent: agentID), place.pane.retirement == nil,
            let backlog = place.project.rootBacklog
        else { return Self.unknown(agentID) }
        // What the window changed goes to the host first: the host changes the backlog as it keeps it.
        await backlog.flush()
        let answer: AgentToolAnswer
        switch await app.runInHost(tool, arguments: arguments, agentID: agentID) {
        case .success(let answered):
            answer = answered
        case .failure(let error):
            // Re-read after the failure: a change may have gone through.
            await backlog.reload()
            return .error(AppStore.hostToolFailure(tool, error, check: BacklogMCPTools.backlogList))
        }
        if tool != BacklogMCPTools.backlogList, tool != BacklogMCPTools.backlogGet { await backlog.reload() }
        // Re-check after await: the tab may have closed, or the pane retired or moved, meanwhile.
        if let change = answer.backlog, let place = app.place(ofAgent: agentID), place.pane.retirement == nil {
            let items = change.items.map { BacklogNotice.Item(task: $0.task, index: $0.index) }
            app.noteBacklog(BacklogNotice.Change(change.kind), of: items, by: place.tab, in: place.project)
        }
        return answer.result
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
            text: BacklogToolAnswers.text(of: ["project": .string(caller.projectName), "tasks": .array(tasks)])
        )
    }

    private func get(_ arguments: [String: JSONValue], for caller: Caller) -> MCPToolResult {
        let number: Int
        switch BacklogToolArguments.number(arguments) {
        case .success(let read): number = read
        case .failure(let error): return .error(error.message)
        }
        guard let task = caller.backlog.task(number) else { return .error(Self.message(.noTask(number))) }
        return MCPToolResult(text: BacklogToolAnswers.text(of: json(of: task, for: caller, withBody: true)))
    }

    /// A task as the tools show it: `where` names the workspace by its tools name, or `main`.
    private func json(of task: BacklogTask, for caller: Caller, withBody: Bool) -> JSONValue {
        let path = task.link?.workspace?.path
        let listed = path.flatMap { path in caller.project?.workspaces.first { PathKey.normalized($0.path) == path } }
        let place = listed.flatMap { caller.project?.toolName(of: $0) }
        return BacklogToolAnswers.json(of: task, withBody: withBody, place: place)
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
            return MCPToolResult(text: BacklogToolAnswers.added(task, place: nil))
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
        if update.status == .inProgress {
            return .error(
                "You, the agent, are in Scratch and work in no project, so a task can't go in progress with you. "
                    + "An agent in that project can take it."
            )
        }
        let wasDone = backlog.task(update.number)?.status == .done
        let change = BacklogAgentUpdate(update: update, projects: projects, link: nil, head: nil)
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
        return MCPToolResult(text: BacklogToolAnswers.text(of: json(of: task, for: caller, withBody: false)))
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
        return MCPToolResult(text: BacklogToolAnswers.deleted(removed.task))
    }

    /// Tells the user what the agent of Scratch did to the backlog.
    private func tell(_ change: BacklogNotice.Change, of items: [BacklogNotice.Item], by caller: Caller) {
        app?.noteBacklogFromScratch(change, of: items, agent: caller.agent, root: caller.root)
    }

    /// The projects `names` names, in the caller's backlog; a closed project can't check them.
    private static func projects(_ names: [String], for caller: Caller) -> Result<[String], ProjectsRefusal> {
        guard !names.isEmpty else { return .success([]) }
        guard let project = caller.project else {
            let why = "\(caller.projectName) isn't open in Drakkar, so `projects` can't be checked: leave it out."
            return .failure(ProjectsRefusal(message: why))
        }
        return BacklogToolAnswers.projects(names, known: project.backlogProjectNames)
    }

    typealias ProjectsRefusal = BacklogToolAnswers.ProjectsRefusal

    /// One sentence for the agent on why a change was refused.
    static func message(_ error: BacklogError) -> String {
        BacklogToolAnswers.message(error)
    }
}

extension BacklogNotice.Change {
    /// The change of the notice of what an agent did, as this Mac's host told it.
    init(_ kind: BacklogAgentChange.Kind) {
        switch kind {
        case .added: self = .added
        case .done: self = .done
        case .deleted: self = .deleted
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
