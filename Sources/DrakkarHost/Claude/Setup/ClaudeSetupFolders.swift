import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a server's host keeps the Claude Code it installs for its agents, apart from the user's own.
///
/// The folders of every such agent, and:
///
/// ```
/// <claude>/settings-carried.json the keys of settings.json the client carried the last time
/// <secrets>/claude-token.json    the token or API key the agents sign in with, 0600
/// ```
package struct ClaudeSetupFolders: Sendable, Hashable {
    package let agent: AgentSetupFolders

    package init(_ agent: AgentSetupFolders) {
        self.agent = agent
    }

    var root: URL { agent.root }
    package var home: String { agent.home }
    /// The agents' `CLAUDE_CONFIG_DIR`.
    package var config: URL { agent.config }
    /// The keys of `settings.json` the client carried.
    var carriedSettings: URL { root.appending(path: "settings-carried.json", directoryHint: .notDirectory) }
    /// The agents' `settings.json`.
    var settings: URL { config.appending(path: "settings.json", directoryHint: .notDirectory) }
    /// The sign-in the agents get by a variable.
    var token: URL { agent.secrets.appending(path: "claude-token.json", directoryHint: .notDirectory) }

    /// The folders of the agents' Claude Code, for its sessions.
    package var claudeFolders: ClaudeFolders { ClaudeFolders(root: config) }
}
