import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a host runs one agent: reads its hooks and sessions, asks its flows' checks, finds the process behind its
/// copies, keeps its own folders writable and writes the files its sessions start with.
///
/// The composition root makes one per agent and hands them to the engine through ``HostAgentAdapters``. What the agent
/// can do shows in its optional members: one that runs no flows has no ``flowDialect``, one the host does not install
/// no ``setup``.
package protocol HostAgentAdapter: Sendable {
    /// The agent it runs.
    var kind: AgentKind { get }
    /// What general code knows of the agent's files, copies and locks.
    var profile: AgentProfile { get }
    /// Reads the agent's hooks and status line.
    var hookReader: any AgentHookReader.Type { get }
    /// How the agent asks a flow line's check, `nil` for an agent that runs no flows.
    var flowDialect: (any FlowDialect)? { get }
    /// How soon the agent follows up its own events.
    var timings: AgentTimings { get }
    /// The folders the agent writes in its normal work, writable from any workspace.
    var alwaysWritable: [URL] { get }
    /// The agent as a server's host installs and signs it in for its agents; `nil` where they run the user's own, as
    /// on a Mac.
    var setup: (any HostAgentSetup)? { get }
    /// The variables the agent's sessions set, which a run drops from what it inherits.
    var sessionVariables: SessionVariables { get }
    /// What the agent runs by itself as it loads a skill's text, which approvals ask Allow for.
    var flowLoadCommands: any FlowLoadCommands { get }

    /// Returns what tells the process behind a lock the agent wrote and the copies it made on `platform`.
    func copyProbe(on platform: any HostPlatform) -> any AgentCopyProbe

    /// Returns the agent's sessions on `machine`.
    func sessions(on machine: AgentSessionsMachine) -> AgentSessions

    /// Returns the root of the agent's flow plugins in the data folder `folder`.
    func flowPluginRoot(in folder: URL) -> URL

    /// Writes the files a session of an automation goes on with in a terminal: the servers of its run and the skills
    /// of the automation, as its run had them.
    ///
    /// - Parameters:
    ///   - servers: The servers the run had.
    ///   - automation: The automation's folder.
    ///   - model: The automation's model, checked here; `nil` for the agent's default.
    ///   - folder: The folder of the session's files, owner-only.
    /// - Returns: The files, and the automation's folder at its real path, where the session ran.
    /// - Throws: ``AgentHeadlessRefusal``.
    func writeAutomationSessionFiles(
        servers: [AgentMCPServer],
        automation: URL,
        model: String?,
        into folder: URL
    ) throws(AgentHeadlessRefusal) -> (folder: String, files: AgentSessionFiles)

    /// Writes the files the agents a server's host launches start with, for its hook endpoint, into the host's
    /// `support/` folder, replacing those of an earlier start.
    ///
    /// - Parameters:
    ///   - hookURL: Where the hooks post, `http://127.0.0.1:<port>/hook`.
    ///   - token: The token every hook and tool call carries.
    ///   - folders: Where the files go and where the user's own agent is.
    ///   - env: The variables the settings put over the project's and the user's
    ///     (``HostAgentSetup/agentSettingsEnvironment()``).
    /// - Returns: The files, and what was left out, which the caller logs: the agents start without it.
    /// - Throws: ``AgentFileFailure`` when the settings file cannot be written.
    func writeServerFiles(
        hookURL: String,
        token: String,
        in folders: ServerAgentFolders,
        env: [String: String]
    ) throws(AgentFileFailure) -> (files: AgentLaunchFiles, leftOut: [AgentFileFailure])
}

/// Where a server's host writes the files its agents start with, and where the user's own agent is found.
package struct ServerAgentFolders: Sendable {
    /// The host's `support/` folder.
    package var support: URL
    /// The user's home on the server, where the user's own agent is found as it finds itself.
    package var home: String
    /// The host's environment, which may name the user's own agent's folder.
    package var environment: [String: String]

    package init(support: URL, home: String, environment: [String: String]) {
        self.support = support
        self.home = home
        self.environment = environment
    }
}

/// The agent adapters of a host, by kind.
package struct HostAgentAdapters: Sendable {
    private let adapters: [AgentKind: any HostAgentAdapter]
    /// The adapter of ``AgentKind/defaultAgent``: it reads the hooks of an agent of a kind none runs, and its sessions
    /// are what `sessions.*` serves.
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

    /// The words every agent the host runs flows for keeps for its own skills and agents, which no name of a line or
    /// set may start with.
    var reservedFlowNames: [String] {
        all.flatMap { $0.flowDialect?.reservedNames ?? [] }
    }
}
