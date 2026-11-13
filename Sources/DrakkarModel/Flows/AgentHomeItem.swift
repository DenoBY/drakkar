#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An agent, skill or command of the agent's folder in the user's home, as a line it can become in
/// a flow.
///
/// What a flow line has no field for is left out and listed in ``dropped``.
package struct AgentHomeItem: Sendable, Hashable, Identifiable {
    package enum Kind: Sendable, Hashable {
        case agent, skill, command
    }

    package var kind: Kind
    /// The file inside the agent's home folder, such as `agents/reviewer.md`.
    package var path: String
    /// The line it becomes; its id is a ``FlowSlug`` that the flow may still need to make unique.
    package var line: FlowLine
    /// What does not come along, such as `color` or `tools: Bash, Edit`.
    package var dropped: [String]

    package var id: String { path }

    package init(kind: Kind, path: String, line: FlowLine, dropped: [String]) {
        self.kind = kind
        self.path = path
        self.line = line
        self.dropped = dropped
    }
}
