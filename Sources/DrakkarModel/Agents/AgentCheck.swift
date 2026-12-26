#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Whether an agent can start on this Mac, for its tab, Welcome and Settings › Agents.
package enum AgentCheck: Sendable, Hashable {
    case ready(FoundAgent)
    case unready(AgentUnready)

    package var found: FoundAgent? {
        switch self {
        case .ready(let agent), .unready(.tooOld(let agent, _)), .unready(.signedOut(let agent)): agent
        case .unready(.notFound): nil
        }
    }
}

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

package enum AgentUnready: Sendable, Hashable {
    /// No program: `configuredPath` is the path from Settings when that one is wrong, `lookup` how it was looked up,
    /// such as `zsh -l -c 'command -v claude'`.
    case notFound(configuredPath: String?, lookup: String)
    case tooOld(FoundAgent, minimum: AgentVersion)
    case signedOut(FoundAgent)

    package var word: String {
        switch self {
        case .notFound: "not found"
        case .tooOld: "too old"
        case .signedOut: "not signed in"
        }
    }
}

package enum AgentCheckDepth: Sendable, Hashable {
    /// What a start needs: only what would fail in the tab without a word.
    case start
    case full
}
