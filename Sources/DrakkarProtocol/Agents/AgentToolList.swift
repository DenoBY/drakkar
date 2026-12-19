import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Who this Mac's window says asks for Drakkar's tools, with what only the window knows of it.
package enum AgentToolListCaller: Codable, Hashable, Sendable {
    /// The agent of a pane of one of the window's projects, with the branch types the Settings offer and whether its
    /// tab is in a folder the project lists: elsewhere the window answers no workspace tool.
    case pane(branchTypes: [String], listed: Bool = true)
    /// The agent of the window's Scratch, which no host places, with the projects on Drakkar's list: the engine
    /// believes it of no pane it placed in a project.
    case scratch(projects: [ListedProject])
}

/// The agent whose tools this Mac's window asks the engine for (``RPCMethod/agentToolList``).
package struct AgentToolListParams: Codable, Hashable, Sendable {
    /// The pane of the agent, as `X-Drakkar-Agent` names it.
    package var agentID: String
    package var agent: AgentKind
    package var caller: AgentToolListCaller

    package init(agentID: String, agent: AgentKind, caller: AgentToolListCaller) {
        self.agentID = agentID
        self.agent = agent
        self.caller = caller
    }
}

/// What Drakkar's MCP server gives an agent: its tools and what it is told of where it runs.
package struct AgentToolList: Codable, Hashable, Sendable {
    /// The entries of `tools/list`; none for a pane the engine does not know.
    package var tools: [MCPTool]
    /// The instructions of `initialize`; `nil` for a pane the engine does not know.
    package var instructions: String?

    package init(tools: [MCPTool], instructions: String?) {
        self.tools = tools
        self.instructions = instructions
    }

    /// What an agent the engine does not know gets.
    package static let none = AgentToolList(tools: [], instructions: nil)
}

extension RPCMethod where Params == AgentToolListParams, Result == StreamedAnswer {
    /// The tools and instructions of an agent of this Mac's window, as the host's `/mcp` gives its own.
    ///
    /// The ``AgentToolList`` comes on the stream: the tools' descriptions can outgrow an RPC frame.
    package static var agentToolList: Self { Self("agent.toolList", changesState: false) }
}

extension HostClient {
    /// Asks the host for the tools and instructions of the agent `params` names (``RPCMethod/agentToolList``).
    package func agentToolList(_ params: AgentToolListParams) async throws(HostError) -> AgentToolList {
        let opened = try await open(.agentToolList, params)
        return try await StreamedAnswer.read(AgentToolList.self, from: opened.stream)
    }
}
