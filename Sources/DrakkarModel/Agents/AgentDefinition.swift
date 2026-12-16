#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What one agent is, on the Mac and on a server's host alike: its files, its session variables, how it starts in a
/// pane, how it runs flows, how soon it follows up its events and how its output and status line read.
///
/// The Mac's adapters and a host's each hold their agent's, so both read the same description; a new agent is a new
/// definition in ``AgentDefinitions/known``.
package protocol AgentDefinition: Sendable {
    /// The agent it describes.
    var kind: AgentKind { get }
    /// What general code knows of the agent's files, copies and locks.
    var profile: AgentProfile { get }
    /// The variables the agent's sessions set, which Drakkar drops from what it inherits.
    var sessionVariables: SessionVariables { get }
    /// How the agent runs flows: its check calls and replies, and its words for Settings › Flows; `nil` for an agent
    /// that runs no flows.
    var flowDialect: (any FlowDialect)? { get }
    /// What the agent runs by itself as it loads a skill's text, which approvals ask Allow for.
    var flowLoadCommands: any FlowLoadCommands { get }
    /// How soon the agent follows up its own events.
    var timings: AgentTimings { get }
    /// The command the agent puts in Drakkar's shells, whose runs report to their pane; `nil` for none.
    var shellCommand: ShellCommand? { get }

    /// Reads what the agent's status line posts.
    ///
    /// - Parameter body: The status line input as the agent passed it.
    /// - Returns: The usage it reports.
    /// - Throws: When the body is not the agent's status line input.
    func usage(statusLine body: Data) throws -> AgentUsage

    /// Returns what a whole line of a run's output says for a person; scripts print into the same output.
    ///
    /// - Parameters:
    ///   - line: The line, without its line break.
    ///   - servers: The connections there are, by full name, for telling the agent's own name of a tool back.
    /// - Returns: The lines to show, none for what only the program reads; the part of a line that tells an error
    ///   is marked here, as the agent's format tells it, so that no one looks for it in the words.
    func readableHeadlessLines(of line: Data, servers: Set<String>) -> [RunOutputLine]

    /// Returns what a code of a failed run means for the person, as ``AgentHeadlessResult/failureCode`` gave it.
    ///
    /// - Parameter code: The code.
    /// - Returns: The explanation, `nil` for a code the agent doesn't know.
    func headlessFailureExplanation(of code: String) -> RunFailureExplanation?

    /// Returns what starts the agent in a pane for `request`, the same on this Mac and on a server.
    ///
    /// - Parameter request: The session, folders, profile, files and hook address of the start.
    /// - Returns: The arguments after the program and the variables the start sets.
    func command(for request: AgentCommandRequest) -> AgentCommand
}

extension AgentDefinition {
    /// What its flow dialect runs as it loads text; an agent that runs no flows runs nothing.
    package var flowLoadCommands: any FlowLoadCommands {
        flowDialect ?? AnyAgentLoadCommands([])
    }

    /// An agent puts no command in shells unless it says so.
    package var shellCommand: ShellCommand? { nil }

    /// An agent with no format of its own prints for people.
    package func readableHeadlessLines(of line: Data, servers: Set<String>) -> [RunOutputLine] {
        [RunOutputLine(line.lossyUTF8)]
    }

    /// An agent with no codes of its own explains none.
    package func headlessFailureExplanation(of code: String) -> RunFailureExplanation? { nil }
}

/// The agents of a build, by kind.
package struct AgentDefinitions: Sendable {
    private let agents: [AgentKind: any AgentDefinition]
    /// The definition of ``AgentKind/defaultAgent``, which speaks for agents where no kind is known.
    package let defaultAgent: any AgentDefinition
    /// What general code knows of the agents' files, copies and locks, in the order of ``AgentKind/agents``.
    package let registry: AgentRegistry
    /// The variables each agent's sessions set, which Drakkar drops from what it inherits.
    package let sessionVariables: [SessionVariables]
    /// The commands the agents put in Drakkar's shells, whose runs report to their pane.
    package let shellCommands: [ShellCommand]
    /// The words every agent reserves for the skills and agents of its plugins, which no flow name may start with: a
    /// flow is built into each agent's plugin.
    package let reservedFlowNames: [String]
    /// What any agent runs by itself as it loads a skill's text: a flow is built into each agent's plugin, so a line
    /// waits for Allow when any of them would run something.
    package let flowLoadCommands: any FlowLoadCommands
    /// The default agent's flow dialect, whose words Settings › Flows speaks.
    package let flowDialect: any FlowDialect

    /// Makes the set; a later definition of the same kind replaces an earlier one.
    ///
    /// - Precondition: `agents` holds the definition of ``AgentKind/defaultAgent``, and it runs flows.
    package init(_ agents: [any AgentDefinition]) {
        let byKind = Dictionary(agents.map { ($0.kind, $0) }) { _, later in later }
        guard let defaultAgent = byKind[.defaultAgent], let flowDialect = defaultAgent.flowDialect else {
            preconditionFailure("Drakkar runs no agents without the default agent, which runs flows")
        }
        let all = AgentKind.agents.compactMap { byKind[$0] }
        var seen = Set<String>()
        self.agents = byKind
        self.defaultAgent = defaultAgent
        self.flowDialect = flowDialect
        registry = AgentRegistry(all.map(\.profile))
        sessionVariables = all.map(\.sessionVariables)
        shellCommands = all.compactMap(\.shellCommand)
        reservedFlowNames = all.flatMap { $0.flowDialect?.reservedNames ?? [] }.filter { seen.insert($0).inserted }
        flowLoadCommands = AnyAgentLoadCommands(all.map(\.flowLoadCommands))
    }

    /// The definition of an agent, `nil` for a kind none describes.
    package subscript(kind: AgentKind) -> (any AgentDefinition)? {
        agents[kind]
    }

    /// Every definition, in the order of ``AgentKind/agents``.
    package var all: [any AgentDefinition] {
        AgentKind.agents.compactMap { agents[$0] }
    }

    /// The agent that reads what an agent of `kind` posts: its own, the default agent for a kind none describes.
    package func speaking(_ kind: AgentKind) -> any AgentDefinition {
        agents[kind] ?? defaultAgent
    }

    /// How soon the agent of `kind` follows up its own events; the default agent's pace for a kind none describes.
    package func timings(of kind: AgentKind) -> AgentTimings {
        speaking(kind).timings
    }
}
