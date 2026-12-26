/// Program running in a pane: a coding agent or a plain shell.
///
/// Only which one: what an agent is comes from its ``AgentDefinition`` (``AgentKind/definition``).
package enum AgentKind: String, Sendable, Hashable, Codable, CaseIterable {
    case claude
    #if DEBUG
        case fake
    #endif
    case shell

    /// The coding agents this build knows, in the order its interface lists them.
    package static let agents = allCases.filter(\.isAgent)

    /// The agent a new tab or workspace starts when nothing chose another.
    package static let defaultAgent = AgentKind.claude

    /// The agent a server's host installs and signs in for its agents (`agentSetup.*`).
    package static let serverAgent = defaultAgent

    /// Whether it is a coding agent, with a session, a status and hooks, rather than a shell.
    package var isAgent: Bool { self != .shell }

    /// The name Drakkar's interface gives it: `claude`, `shell`.
    package var name: String { rawValue }
}
