import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a host runs one agent: reads its hooks, asks its flows' checks, finds the process behind its copies and
/// keeps its own folders writable.
///
/// The composition root makes one per agent and hands them to the engine through ``HostAgentAdapters``; a new agent
/// is a new adapter beside Claude Code's.
package protocol HostAgentAdapter: Sendable {
    /// The agent it runs.
    var kind: AgentKind { get }
    /// What general code knows of the agent's files, copies and locks.
    var profile: AgentProfile { get }
    var capabilities: AgentCapabilities { get }
    /// Reads the agent's hooks and status line.
    var hookReader: any AgentHookReader.Type { get }
    /// How the agent asks a flow line's check, `nil` for an agent that runs no flows.
    var flowDialect: (any FlowDialect)? { get }
    /// How soon the agent follows up its own events.
    var timings: AgentTimings { get }
    /// The folders the agent writes in its normal work, writable from any workspace.
    var alwaysWritable: [URL] { get }

    /// Returns what tells the process behind a lock the agent wrote and the copies it made on `platform`.
    func copyProbe(on platform: any HostPlatform) -> any AgentCopyProbe
}

/// The agent adapters of a host, by kind.
package struct HostAgentAdapters: Sendable {
    private let adapters: [AgentKind: any HostAgentAdapter]
    /// The adapter of ``AgentKind/defaultAgent``, which reads the hooks of an agent of a kind none runs.
    package let defaultAgent: any HostAgentAdapter
    /// What general code knows of the agents' files, copies and locks.
    package let registry: AgentRegistry

    /// Makes the set; a later adapter of the same kind replaces an earlier one.
    ///
    /// - Parameters:
    ///   - adapters: The adapters.
    ///   - registry: The profiles general code reads in place of the adapters' own, such as none for a test whose
    ///     workspaces carry no agent's files; `nil` takes the adapters'.
    /// - Precondition: `adapters` holds the adapter of ``AgentKind/defaultAgent``.
    package init(_ adapters: [any HostAgentAdapter], registry: AgentRegistry? = nil) {
        let byKind = Dictionary(adapters.map { ($0.kind, $0) }) { _, later in later }
        guard let defaultAgent = byKind[.defaultAgent] else {
            preconditionFailure("A host runs no agents without the default agent's adapter")
        }
        self.adapters = byKind
        self.defaultAgent = defaultAgent
        self.registry = registry ?? AgentRegistry(AgentKind.agents.compactMap { byKind[$0]?.profile })
    }

    /// The adapter of an agent, `nil` for a kind none runs.
    package subscript(kind: AgentKind) -> (any HostAgentAdapter)? {
        adapters[kind]
    }

    /// Every adapter, in the order of ``AgentKind/agents``.
    package var all: [any HostAgentAdapter] {
        AgentKind.agents.compactMap { adapters[$0] }
    }

    /// The adapter that reads the hooks of `kind`: its own, the default agent's for a kind none runs.
    func reading(_ kind: AgentKind) -> any HostAgentAdapter {
        adapters[kind] ?? defaultAgent
    }

    /// How soon the agent of `kind` follows up its own events; the default agent's pace for a kind none runs.
    func timings(of kind: AgentKind) -> AgentTimings {
        reading(kind).timings
    }

    /// The adapter of an agent a server's host installs and launches itself (`agent.run`), `nil` for any other kind.
    func launched(_ kind: AgentKind) -> (any HostAgentAdapter)? {
        adapters[kind].flatMap { $0.capabilities.installsOnServer ? $0 : nil }
    }

    /// The words every agent the host runs flows for keeps for its own skills and agents, which no name of a line or
    /// set may start with.
    var reservedFlowNames: [String] {
        all.flatMap { $0.flowDialect?.reservedNames ?? [] }
    }
}
