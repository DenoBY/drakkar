/// Program running in a pane: a coding agent or a plain shell.
///
/// Only which one: what an agent is comes from its ``AgentDefinition`` (``AgentKind/definition``).
package enum AgentKind: String, Sendable, Hashable, Codable, CaseIterable {
    case claude
    case codex
    #if DEBUG
        case fake
    #endif
    case shell

    /// The coding agents this build knows, in the order its interface lists them.
    package static let agents = allCases.filter(\.isAgent)

    /// The main agent until the user picks one, which every build runs; what starts an agent asks the settings
    /// (`Settings.mainAgent`).
    package static let defaultAgent = AgentKind.claude

    /// The agent of saved data, a hook or a call that names none: Claude was the only one when those were written,
    /// whichever agent is the main one now.
    package static let impliedAgent = AgentKind.claude

    /// The agent a server's host installs and signs in for its agents (`agentSetup.*`).
    package static let serverAgent = AgentKind.claude

    /// Whether it is a coding agent, with a session, a status and hooks, rather than a shell.
    package var isAgent: Bool { self != .shell }

    /// Its id, which is its command too: `claude`, `shell`.
    ///
    /// The interface says ``displayName``.
    package var name: String { rawValue }
}
