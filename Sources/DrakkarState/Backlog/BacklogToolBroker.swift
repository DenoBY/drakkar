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
    weak var app: (any BacklogToolApp)?

    init(app: any BacklogToolApp) {
        self.app = app
    }

    /// Runs backlog tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        switch app?.toolCaller(ofAgent: agentID) {
        case .project:
            return await callForProject(tool: tool, arguments: arguments, agentID: agentID)
        case .scratch(let pane):
            return await callInScratch(tool: tool, arguments: arguments, pane: pane)
        case nil:
            return Self.unknown(agentID)
        }
    }

    /// The error of a pane Drakkar does not know.
    private static func unknown(_ agentID: String) -> MCPToolResult {
        .error(DrakkarMCPTools.noPane(agentID))
    }

    /// Runs the tool for the project's agent in pane `agentID` and tells the user what it did.
    private func callForProject(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        guard let app, let place = app.place(ofAgent: agentID), let backlog = place.project.rootBacklog
        else { return Self.unknown(agentID) }
        let answer = await app.runBacklogTool(tool, arguments, agentID: agentID, backlog: backlog)
        // Re-check after await: the tab may have closed, or the pane moved, meanwhile.
        if let change = answer.backlog, let place = app.place(ofAgent: agentID) {
            let kind = BacklogNotice.Change(change.kind)
            app.backlogs.noteBacklog(
                kind,
                of: Self.items(of: change),
                by: place.pane.kind,
                tab: place.tab,
                in: place.project
            )
        }
        return answer.result
    }

    /// Runs the tool for the agent of Scratch in `pane`, on the backlog of the project it names, and tells the user
    /// what it did.
    private func callInScratch(tool: String, arguments: [String: JSONValue], pane: PaneModel) async -> MCPToolResult {
        guard let app else { return Self.unknown(pane.agentID) }
        let named = arguments[BacklogMCPTools.backlogOfKey]?.stringValue
        let root = named.flatMap { try? app.listedProject($0).get().root }
        let backlog = root.map(app.backlogs.backlog(atRoot:))
        await backlog?.load()
        // Re-check after await: the tab may have closed, or taken another pane, meanwhile.
        guard let tab = app.scratch.tab(of: pane) else { return Self.unknown(pane.agentID) }
        // Read before the change: the tab may close while it is made.
        let (source, place) = (app.scratch.noticeSource(of: pane), app.scratch.noticeTitle(of: tab))
        let facts = BacklogToolFacts(projects: app.toolProjects, open: root.flatMap(app.backlogs.backlogToolFacts(at:)))
        let answer = await app.runBacklogTool(
            tool,
            arguments,
            agentID: pane.agentID,
            backlog: backlog,
            context: .scratch(.backlog(facts))
        )
        if let change = answer.backlog, let root {
            let kind = BacklogNotice.Change(change.kind)
            app.backlogs.noteBacklogFromScratch(
                kind,
                of: Self.items(of: change),
                from: source,
                place: place,
                root: root
            )
        }
        return answer.result
    }

    private static func items(of change: BacklogAgentChange) -> [BacklogNotice.Item] {
        change.items.map { BacklogNotice.Item(task: $0.task, index: $0.index) }
    }
}

@MainActor
protocol BacklogToolApp: ToolCallersApp, HostToolsApp {
    func place(ofAgent agentID: String) -> AppStore.AgentPlace?
    func listedProject(_ reference: String) -> Result<Project, ToolProjectRefusal>
    var toolProjects: [ListedProject] { get }
    var backlogs: Backlogs { get }
    var scratch: ScratchStore { get }
}

extension AppStore: BacklogToolApp {}

extension BacklogToolApp {
    /// Has this Mac's host run the tool, then reads `backlog` again after a change.
    ///
    /// - Returns: The host's answer, or the error the agent reads when it gave none.
    fileprivate func runBacklogTool(
        _ tool: String,
        _ arguments: [String: JSONValue],
        agentID: String,
        backlog: BacklogStore?,
        context: ToolContext = .agent
    ) async -> AgentToolAnswer {
        // What the window changed goes to the host first: the host changes the backlog as it keeps it.
        await backlog?.flush()
        switch await runInHost(tool, arguments: arguments, agentID: agentID, context: context) {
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
