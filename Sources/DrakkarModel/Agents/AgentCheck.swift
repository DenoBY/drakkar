#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Whether an agent can start on this Mac, for its tab, Welcome and Settings › Agents.
package enum AgentCheck: Sendable, Hashable {
    case ready(FoundAgent)
    case unready(AgentUnready)

    /// The program, `nil` when there is none.
    package var found: FoundAgent? {
        switch self {
        case .ready(let agent), .unready(.tooOld(let agent, _)), .unready(.signedOut(let agent)): agent
        case .unready(.notFound): nil
        }
    }
}

/// An agent's program on this Mac.
package struct FoundAgent: Sendable, Hashable {
    package var program: URL
    /// `nil` when no one asked, or the program did not tell one.
    package var version: String?

    package init(program: URL, version: String? = nil) {
        self.program = program
        self.version = version
    }

    package var path: String { program.path(percentEncoded: false) }
}

/// Why an agent can't start on this Mac.
package enum AgentUnready: Sendable, Hashable {
    /// No program: `configuredPath` is the path from Settings when that one is wrong, `lookup` how it was looked up,
    /// such as `zsh -l -c 'command -v claude'`.
    case notFound(configuredPath: String?, lookup: String)
    case tooOld(FoundAgent, minimum: AgentVersion)
    case signedOut(FoundAgent)

    /// The word next to the dot of its pane.
    package var word: String {
        switch self {
        case .notFound: "not found"
        case .tooOld: "too old"
        case .signedOut: "not signed in"
        }
    }
}

/// How much an ``AgentCheck`` asks of the program.
package enum AgentCheckDepth: Sendable, Hashable {
    /// What a start needs: only what would fail in the tab without a word.
    case start
    /// The version and the sign-in too, for a page that shows them.
    case full
}
