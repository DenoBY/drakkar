#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension AgentDefinitions {
    /// The agents of this build: the one list a new agent joins.
    package static let known = AgentDefinitions([ClaudeAgent(), CodexAgent()])
}

extension AgentKind {
    /// The agents a user may pick, in the order of ``agents``: one still being built is known, not offered.
    #if DEBUG
        package static var offered: [AgentKind] {
            let tried = ProcessInfo.processInfo.environment[triedAgentsVariable]?.split(separator: ",") ?? []
            return ready + agents.filter { agent in tried.contains { $0 == agent.rawValue } }
        }

        /// Names the agents still being built that a debug build offers too, separated by commas.
        package static let triedAgentsVariable = "DRAKKAR_TRIED_AGENTS"
    #else
        package static var offered: [AgentKind] { ready }
    #endif

    private static let ready: [AgentKind] = [.claude]

    /// What the agent of this kind is, `nil` for a shell.
    package var definition: (any AgentDefinition)? {
        AgentDefinitions.known[self]
    }

    /// The agent's name in sentences about itself, such as `Claude`; `shell` for a shell.
    package var displayName: String { definition?.displayName ?? name }

    /// The product's name in sentences, such as `Claude Code`; `shell` for a shell.
    package var productName: String { definition?.productName ?? name }

    /// The mark before its name in Drakkar's interface: the agent's own, `❯` for a shell.
    package var mark: String { definition?.mark ?? "❯" }

    /// The page that tells how to install the agent; `nil` for a shell.
    package var installGuide: URL? { definition?.installGuide }

    /// What a person runs in a terminal to sign the agent in; `nil` for a shell.
    package var signInCommand: String? { definition?.signInCommand }

    /// The user's own instruction files of the agent in words; `nil` for a shell.
    package var instructionFiles: String? { definition?.instructionFiles }

    package var permissionModes: [AgentPermissionMode] { definition?.permissionModes ?? [] }

    package var models: [AgentModel] { definition?.models ?? [] }

    package func newSessionID() -> String? { definition?.newSessionID() }

    /// Returns whether the program keeps the variable `name` for itself; a shell keeps none.
    package func ownsVariable(_ name: String) -> Bool {
        definition?.ownsVariable(name) ?? false
    }
}
