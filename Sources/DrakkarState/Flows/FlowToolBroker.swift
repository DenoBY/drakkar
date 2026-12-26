import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// Answers the flow tools of Drakkar's MCP server (`FlowMCPTools`) to this Mac's agents by asking this Mac's host.
///
/// The caller is only the pane named by `X-Drakkar-Agent` (``AppStore/toolCaller(ofAgent:)``); an unknown or retired
/// pane gets an error result. The host reads and checks over its copy of the flows, which the window first waits to
/// reach it with the preferences that name each project's flow, told what only the window knows (`ToolContext`):
/// whether the caller is the agent of Scratch, which reaches every flow, and the projects that chose each flow. A
/// change the host checked the window applies as its agent's (``FlowsStore/applyAgentChange(_:by:scope:)``), so it
/// waits for the user's Allow, and answers with what it did. Nothing here runs git or touches
/// files outside the flows (SEC-5).
@MainActor
final class FlowToolBroker {
    weak var app: (any FlowToolApp)?

    init(app: any FlowToolApp) {
        self.app = app
    }

    /// Runs flow tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        guard let app, app.toolCaller(ofAgent: agentID) != nil else { return .error(DrakkarMCPTools.noPane(agentID)) }
        guard app.flows.isLoaded else { return .error(FlowToolAnswers.stillReading) }
        let flows = app.flows
        await flows.sentToThisMac()
        // Re-check after await: the pane may have gone meanwhile.
        guard let caller = app.toolCaller(ofAgent: agentID) else { return .error(DrakkarMCPTools.noPane(agentID)) }
        let root = Self.root(of: caller)
        let context: ToolContext = root == nil ? .scratch(.flow(chosenBy: Self.chosenBy(in: flows))) : .pane(.flow)
        let answer: AgentToolAnswer
        switch await app.runInHost(tool, arguments: arguments, agentID: agentID, context: context) {
        case .success(let answered): answer = answered
        case .failure(let error): return .error(AppStore.hostToolFailure(tool, error, check: FlowMCPTools.flowGet))
        }
        guard let change = answer.flow else { return answer.result }
        // Re-check after await: the pane may have gone, or moved to another project, while the host checked the change.
        guard let caller = app.toolCaller(ofAgent: agentID), Self.root(of: caller) == root else {
            return .error(DrakkarMCPTools.noPane(agentID))
        }
        let author = FlowChangeAuthor(agent: caller.agent, agentID: agentID, host: .thisMac)
        let scope =
            root.map { ProposalScope.project(root: $0, own: flows.ownFlow(forProject: $0)?.slug) } ?? .everything
        do throws(FlowProposalRefusal) {
            let applied = try await flows.applyAgentChange(change, by: author, scope: scope)
            return MCPToolResult(text: BacklogToolAnswers.text(of: applied.answer(inProject: root != nil)))
        } catch {
            return .error(error.answer ?? error.failure?.toolAnswer ?? FlowToolAnswers.notChanged(error.reason))
        }
    }

    /// The root of the caller's project, `nil` in Scratch.
    private static func root(of caller: AgentToolCaller) -> URL? {
        guard case .project(let place) = caller else { return nil }
        return place.project.project.root
    }

    /// The names of the projects that chose each flow, by its slug.
    private static func chosenBy(in flows: FlowsStore) -> [String: [String]] {
        Dictionary(flows.flows.map { ($0.slug, flows.projectNames(following: $0.slug)) }) { first, _ in first }
    }
}

@MainActor
protocol FlowToolApp: ToolCallersApp, HostToolsApp {
    var flows: FlowsStore { get }
}

extension AppStore: FlowToolApp {}

/// The words of a flow notice.
enum FlowChangeText {
    /// `<agent> <verb> a group · <name>`: `<agent> created a group · Planning`, `<agent> renamed a group · Plan`,
    /// `<agent> turned off a group · Planning`, `<agent> changed a group · Planning`.
    static func groupTitle(_ group: FlowGroup, previous: FlowGroup?, agent: AgentKind) -> String {
        let verb: String
        if let previous {
            var renamed = previous
            renamed.name = group.name
            var switched = previous
            switched.enabled = group.enabled
            verb =
                renamed == group
                ? "renamed" : switched == group ? (group.enabled ? "turned on" : "turned off") : "changed"
        } else {
            verb = "created"
        }
        return "\(agent.displayName) \(verb) a group · \(group.name)"
    }

    /// The line's title, or its file's name without one.
    static func name(of line: FlowLine) -> String {
        line.title.isEmpty ? line.place.name : line.title
    }

    static func noun(of line: FlowLine) -> String {
        FlowsPage.kindLabel(of: line).lowercased()
    }
}
