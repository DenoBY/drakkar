import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// Answers the backlog tools of Drakkar's MCP server (`BacklogMCPTools`) by asking this Mac's host, which keeps the
/// backlogs.
///
/// The caller is only the pane named by `X-Drakkar-Agent` (``AppStore/toolCaller(ofAgent:)``); an unknown or retired
/// pane gets an error result. A project's agent works with its project's backlog. The agent of Scratch names any
/// project on Drakkar's list, open or not, and works in none, so it can't take a task: the window tells the host its
/// list and what it knows of the named project (`BacklogToolFacts`). Then the window reads the backlog again and tells
/// the user what the agent did. Nothing else runs git (SEC-5).
@MainActor
final class BacklogToolBroker {
    weak var app: AppStore?

    init(app: AppStore) {
        self.app = app
    }

    /// Runs backlog tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        switch app?.toolCaller(ofAgent: agentID) {
        case .project:
            guard arguments[BacklogMCPTools.backlogOfKey] == nil else {
                return .error(BacklogToolAnswers.ownBacklogOnly)
            }
            return await callForProject(tool: tool, arguments: arguments, agentID: agentID)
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

    /// Runs the tool for the project's agent in pane `agentID` and tells the user what it did.
    private func callForProject(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        guard let app, let place = app.place(ofAgent: agentID), let backlog = place.project.rootBacklog
        else { return Self.unknown(agentID) }
        let answer = await app.runBacklogTool(tool, arguments, agentID: agentID, backlog: backlog)
        // Re-check after await: the tab may have closed, or the pane moved, meanwhile.
        if let change = answer.backlog, let place = app.place(ofAgent: agentID) {
            let kind = BacklogNotice.Change(change.kind)
            app.noteBacklog(kind, of: Self.items(of: change), by: place.tab, in: place.project)
        }
        return answer.result
    }

    /// Runs the tool for the agent of Scratch in `pane`, on the backlog of the project it names, and tells the user
    /// what it did.
    private func callInScratch(tool: String, arguments: [String: JSONValue], pane: PaneModel) async -> MCPToolResult {
        guard let app else { return Self.unknown(pane.agentID) }
        let named = arguments[BacklogMCPTools.backlogOfKey]?.stringValue
        let root = named.flatMap { try? app.listedProject($0).get().root }
        let backlog = root.map(app.backlog(atRoot:))
        await backlog?.load()
        // Re-check after await: a new session may have replaced the pane meanwhile.
        guard app.scratch.pane === pane else { return Self.unknown(pane.agentID) }
        let facts = BacklogToolFacts(projects: app.toolProjects, open: root.flatMap(app.backlogToolFacts(at:)))
        let answer = await app.runBacklogTool(tool, arguments, agentID: pane.agentID, backlog: backlog, facts: facts)
        if let change = answer.backlog, let root {
            let kind = BacklogNotice.Change(change.kind)
            app.noteBacklogFromScratch(kind, of: Self.items(of: change), agent: pane.kind, root: root)
        }
        return answer.result
    }

    private static func items(of change: BacklogAgentChange) -> [BacklogNotice.Item] {
        change.items.map { BacklogNotice.Item(task: $0.task, index: $0.index) }
    }

    /// One sentence for the agent on why a change was refused.
    static func message(_ error: BacklogError) -> String {
        BacklogToolAnswers.message(error)
    }
}

extension AppStore {
    /// Has this Mac's host run the tool, then reads `backlog` again after a change.
    ///
    /// - Returns: The host's answer, or the error the agent reads when it gave none.
    fileprivate func runBacklogTool(
        _ tool: String,
        _ arguments: [String: JSONValue],
        agentID: String,
        backlog: BacklogStore?,
        facts: BacklogToolFacts? = nil
    ) async -> AgentToolAnswer {
        // What the window changed goes to the host first: the host changes the backlog as it keeps it.
        await backlog?.flush()
        switch await runInHost(tool, arguments: arguments, agentID: agentID, backlog: facts) {
        case .success(let answer):
            if tool != BacklogMCPTools.backlogList, tool != BacklogMCPTools.backlogGet { await backlog?.reload() }
            return answer
        case .failure(let error):
            // Re-read after the failure: a change may have gone through.
            await backlog?.reload()
            let text = AppStore.hostToolFailure(tool, error, check: BacklogMCPTools.backlogList)
            return AgentToolAnswer(text: text, isError: true)
        }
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
            guard seen.insert(number).inserted else { return WorkspaceCreationWords.namedTwice(number) }
            guard let task = backlog.task(number) else { return BacklogToolBroker.message(.noTask(number)) }
            if backlog.isHeld(task), let workspace = task.link?.workspace {
                return BacklogToolBroker.message(.heldByWorkspace(workspace))
            }
        }
        return nil
    }
}
