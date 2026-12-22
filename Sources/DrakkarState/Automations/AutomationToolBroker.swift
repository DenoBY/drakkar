import DrakkarModel
import DrakkarProtocol
import Foundation

/// Answers the automation tools of Drakkar's MCP server (`AutomationMCPTools`) to this Mac's agents by asking the host
/// engines, each of which answers for its own machine's automations.
///
/// The caller is only the pane `X-Drakkar-Agent` names (``AppStore/toolCaller(ofAgent:)``). A project's agent asks this
/// Mac's host, which placed its pane. For the agent of Scratch, which no host places, the window asks every machine it
/// shows and puts their lists together; a tool about one automation goes to that automation's machine, and a new one
/// is this Mac's. Each host is told what only the window knows (`AutomationToolFacts`); the window then reads this
/// Mac's automations again, and wakes its background program for a run an agent asked for. Nothing here runs git
/// (SEC-5).
@MainActor
final class AutomationToolBroker {
    weak var app: (any AutomationToolApp)?

    init(app: any AutomationToolApp) {
        self.app = app
    }

    /// The tools about one automation, which its machine answers.
    private static let rowTools: Set<String> = [
        AutomationMCPTools.automationSave, AutomationMCPTools.automationRun, AutomationMCPTools.automationResult,
        AutomationMCPTools.automationRuns,
    ]

    /// Runs tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        switch app?.toolCaller(ofAgent: agentID) {
        case .project:
            return await askThisMac(tool, arguments, agentID: agentID, inScratch: false)
        case .scratch:
            return await callInScratch(tool, arguments, agentID: agentID)
        case nil:
            return .error(DrakkarMCPTools.noPane(agentID))
        }
    }

    // MARK: - Scratch

    private func callInScratch(_ tool: String, _ arguments: [String: JSONValue], agentID: String) async
        -> MCPToolResult
    {
        guard let automations = app?.automations else { return .error(Self.gone) }
        if tool == AutomationMCPTools.automationList {
            return await listEverywhere(agentID: agentID)
        }
        // The window's rows name the automation as the agent saw it listed.
        await automations.refresh()
        if Self.rowTools.contains(tool), let reference = arguments["automation"]?.stringValue,
            let row = try? AutomationToolAnswers.entry(reference, among: automations.entries),
            let server = automations.machine(ofRow: row.slug)
        {
            return await askServer(server, tool, arguments, agentID: agentID)
        }
        return await askThisMac(tool, arguments, agentID: agentID, inScratch: true)
    }

    /// Lists every machine's automations for Scratch, this Mac's first, then each server's in the window's order; a
    /// server that does not answer is listed as the window last read it.
    private func listEverywhere(agentID: String) async -> MCPToolResult {
        guard let app else { return .error(Self.gone) }
        let tool = AutomationMCPTools.automationList
        let own = await askThisMac(tool, [:], agentID: agentID, inScratch: true)
        guard !own.isError else { return own }
        var items = Self.listed(in: own) ?? []
        let automations = app.automations
        for (host, source) in automations.serversInOrder {
            if let client = source.client,
                let answer = try? await client.agentTool(params(tool, [:], agentID: agentID, on: host)),
                !answer.isError, let listed = Self.listed(in: answer.result)
            {
                items += listed
                continue
            }
            let projects = app.toolProjects
            items += automations.entries.filter { automations.machine(ofRow: $0.slug) == host }.map { entry in
                AutomationToolAnswers.json(of: entry) { ListedProjects.name(of: $0, among: projects) }
            }
        }
        return MCPToolResult(text: BacklogToolAnswers.text(of: ["automations": .array(items)]))
    }

    private static func listed(in result: MCPToolResult) -> [JSONValue]? {
        let json = try? JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
        return json?["automations"]?.arrayValue
    }

    /// Has the server `host` answer the agent of Scratch about one of its automations.
    private func askServer(_ host: HostID, _ tool: String, _ arguments: [String: JSONValue], agentID: String) async
        -> MCPToolResult
    {
        guard let app, let source = app.automations.serversInOrder.first(where: { $0.host == host })?.source else {
            return .error(Self.gone)
        }
        guard let client = source.client else {
            return .error(AutomationsStore.offlineRefusal(source.name).description)
        }
        if tool == AutomationMCPTools.automationResult || tool == AutomationMCPTools.automationRuns {
            await app.inboxOfAutomations.writesEnded()
        }
        do throws(HostError) {
            return try await client.agentTool(params(tool, arguments, agentID: agentID, on: host)).result
        } catch {
            return .error(AppStore.hostToolFailure(tool, error, check: Self.check(of: tool)))
        }
    }

    /// The call for the agent of Scratch to the server `host`.
    private func params(_ tool: String, _ arguments: [String: JSONValue], agentID: String, on host: HostID)
        -> AgentToolParams
    {
        let name = app?.automations.serversInOrder.first { $0.host == host }?.source.name ?? host.rawValue
        let machine = AutomationToolFacts.Machine(id: host.rawValue, name: name)
        return AgentToolParams(
            agentID: agentID,
            tool: tool,
            arguments: arguments,
            context: .scratch(.automation(facts(machine: machine, besides: host)))
        )
    }

    // MARK: - This Mac

    /// Has this Mac's host answer the agent, then reads the automations again and wakes the background program for a
    /// run the agent asked for.
    private func askThisMac(_ tool: String, _ arguments: [String: JSONValue], agentID: String, inScratch: Bool) async
        -> MCPToolResult
    {
        guard let app else { return .error(Self.gone) }
        // What the window changed goes to the host first.
        if tool == AutomationMCPTools.automationResult || tool == AutomationMCPTools.automationRuns {
            await app.inboxOfAutomations.writesEnded()
        }
        let facts = facts(machine: nil, besides: nil)
        let context: ToolContext = inScratch ? .scratch(.automation(facts)) : .pane(.automation(facts))
        let answer: AgentToolAnswer
        switch await app.runInHost(tool, arguments: arguments, agentID: agentID, context: context) {
        case .success(let answered):
            answer = answered
        case .failure(let error):
            await app.automations.refresh()
            return .error(AppStore.hostToolFailure(tool, error, check: Self.check(of: tool)))
        }
        if tool == AutomationMCPTools.automationRun, !answer.isError { await app.automations.wakeForAgentRun() }
        if tool == AutomationMCPTools.automationSave || tool == AutomationMCPTools.automationRun {
            await app.automations.refresh()
        }
        return answer.result
    }

    /// What the window tells a host of the call: the projects on its list, and the names the automations of its other
    /// machines take.
    ///
    /// - Parameters:
    ///   - machine: The host's machine as the window knows it, `nil` for this Mac.
    ///   - host: The server the host is, `nil` for this Mac's.
    /// - Returns: The facts for the call.
    private func facts(
        machine: AutomationToolFacts.Machine?,
        besides host: HostID?
    ) -> AutomationToolFacts {
        let automations = app?.automations
        let taken = (automations?.entries ?? []).filter { automations?.machine(ofRow: $0.slug) != host }
        return AutomationToolFacts(
            machine: machine,
            projects: app?.toolProjects ?? [],
            takenNames: taken.map(\.displayName)
        )
    }

    /// The tool that shows whether `tool` went through when its host did not say.
    private static func check(of tool: String) -> String {
        tool == AutomationMCPTools.automationRun
            ? AutomationMCPTools.automationResult : AutomationMCPTools.automationList
    }

    private static let gone = "Drakkar is closing."
}

@MainActor
protocol AutomationToolApp: AnyObject {
    func toolCaller(ofAgent agentID: String) -> AgentToolCaller?
    func runInHost(
        _ tool: String,
        arguments: [String: JSONValue],
        agentID: String,
        context: ToolContext
    ) async -> Result<AgentToolAnswer, HostError>
    var toolProjects: [ListedProject] { get }
    var automations: AutomationsStore { get }
    var inboxOfAutomations: any AutomationsInbox { get }
}

extension AppStore: AutomationToolApp {}
