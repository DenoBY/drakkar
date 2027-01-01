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
    /// The agent's name in sentences about itself, such as its sign-in: `Claude`.
    var displayName: String { get }
    /// The program's name in sentences, such as `Claude Code`.
    var productName: String { get }
    /// The company that makes the agent, such as `Anthropic`.
    var maker: String { get }
    /// The mark before its name in Drakkar's interface, such as `✻`.
    var mark: String { get }
    /// The page that tells how to install the agent.
    var installGuide: URL? { get }
    /// What a person runs in a terminal to sign the agent in, such as `claude /login`.
    var signInCommand: String { get }
    /// Whether the agent's own window asks a signed-out user to sign in, so that a tab may start without a check.
    var asksToSignIn: Bool { get }
    /// The oldest version Drakkar works with in a tab; `nil` when any will do.
    var minimumVersion: AgentVersion? { get }
    /// What a person runs in a terminal to update the agent, such as `codex update`.
    var updateCommand: String { get }
    /// Whether a text typed at its prompt is always a message: a letter answers the question of an agent that says no,
    /// so Drakkar's own texts go to it through its adapter's courier.
    var takesTypedText: Bool { get }
    /// Whether Esc in the middle of its turn has it take the messages that wait at once; one that says no keeps them.
    var sendsQueueOnceInterrupted: Bool { get }
    /// What of Drakkar it works with beyond a tab of this Mac; screens offer it nowhere else.
    var abilities: Set<AgentAbility> { get }
    /// What a server needs for it and how it signs in there; `nil` for an agent that runs on no server.
    var serverSetup: AgentServerSetup? { get }
    var tellsCost: Bool { get }
    /// Whether it tells how full its context is.
    var tellsContext: Bool { get }
    /// The user's own instruction files of the agent in words, such as `CLAUDE.md, skills, agents and commands`.
    var instructionFiles: String { get }
    var instructionFolders: [String] { get }
    /// What general code knows of the agent's files, copies and locks.
    var profile: AgentProfile { get }
    /// The variables the agent's sessions set, which Drakkar drops from what it inherits.
    var sessionVariables: SessionVariables { get }
    /// How the agent loads flows; `nil` for an agent that runs no flows.
    var flowDialect: (any FlowDialect)? { get }
    /// What the agent runs by itself as it loads a skill's text, which approvals ask Allow for.
    var flowLoadCommands: any FlowLoadCommands { get }
    /// How soon the agent follows up its own events.
    var timings: AgentTimings { get }
    var permissionModes: [AgentPermissionMode] { get }
    /// The models Drakkar offers while the agent's program does not tell its own.
    var models: [AgentModel] { get }
    var newAutomationModel: String? { get }
    /// The tools of its own an automation can turn on, in the order the settings show them.
    var automationTools: [AutomationToolName] { get }
    /// Whether every run without a terminal goes in a sandbox that comes with the agent: of a server it needs only user
    /// namespaces. Any other agent takes the server's bubblewrap and socat, for runs with commands alone.
    var bringsSandbox: Bool { get }
    var proxyProbe: AgentProxyProbe { get }
    /// The command the agent puts in Drakkar's shells, whose runs report to their pane; `nil` for none.
    var shellCommand: ShellCommand? { get }
    /// The agent's own tool that messages another running session of it by name; `nil` for none.
    var sessionMessageTool: String? { get }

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

    /// Returns whether the program keeps the variable `name` for itself: a value of it from elsewhere would change how
    /// the program signs in, works or reaches the network.
    func ownsVariable(_ name: String) -> Bool

    /// Returns what starts the agent in a pane for `request`, the same on this Mac and on a server.
    ///
    /// - Parameter request: The session, folders, profile, files and hook address of the start.
    /// - Returns: The arguments after the program and the variables the start sets.
    /// - Throws: ``AgentLaunchError`` when files are missing.
    func command(for request: AgentCommandRequest) throws(AgentLaunchError) -> AgentCommand
    /// The id for a new conversation, which its start names; `nil` for an agent that picks one itself and tells it with
    /// its first event.
    func newSessionID() -> String?
    /// What holds a run without a terminal to the commands `allowed`, asked by the agent's own hook before each call;
    /// `nil` for an agent that holds itself to them.
    func commandGate(allowed: [String]) -> (any AgentCommandGate)?
    /// Where else a renamed session's title shows, under the rename field; `nil` for an agent that shows none.
    var sessionRenameNote: String? { get }
}

extension AgentDefinition {
    /// What its flow dialect runs as it loads text; an agent that runs no flows runs nothing.
    package var flowLoadCommands: any FlowLoadCommands {
        flowDialect ?? AnyAgentLoadCommands([])
    }

    /// An agent puts no command in shells unless it says so.
    package var shellCommand: ShellCommand? { nil }

    package var sessionMessageTool: String? { nil }

    package var automationTools: [AutomationToolName] { [] }

    package var bringsSandbox: Bool { false }

    package var sessionRenameNote: String? { nil }

    package func commandGate(allowed: [String]) -> (any AgentCommandGate)? { nil }

    package func usage(statusLine body: Data) throws -> AgentUsage { throw AgentHasNoStatusLine() }

    /// An agent with no format of its own prints for people.
    package func readableHeadlessLines(of line: Data, servers: Set<String>) -> [RunOutputLine] {
        [RunOutputLine(line.lossyUTF8)]
    }

    /// An agent with no codes of its own explains none.
    package func headlessFailureExplanation(of code: String) -> RunFailureExplanation? { nil }
}

private struct AgentHasNoStatusLine: Error {}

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
    /// The agents that run flows, each with a folder of its own in one.
    package let flowAgents: [AgentKind]
    /// The agents a flow is built for: those of ``flowAgents``, and one still being built, which has no folder yet.
    package let packedAgents: [AgentKind]
    /// The words every agent reserves for the skills and agents of its plugins, which no flow name may start with: a
    /// flow is built into each agent's plugin.
    package let reservedFlowNames: [String]
    /// What any agent runs by itself as it loads a skill's text: a flow is built into each agent's plugin, so a line
    /// waits for Allow when any of them would run something.
    package let flowLoadCommands: any FlowLoadCommands

    /// Makes the set; a later definition of the same kind replaces an earlier one.
    ///
    /// - Precondition: `agents` holds the definition of ``AgentKind/defaultAgent``.
    package init(_ agents: [any AgentDefinition]) {
        let byKind = Dictionary(agents.map { ($0.kind, $0) }) { _, later in later }
        guard let defaultAgent = byKind[.defaultAgent] else {
            preconditionFailure("Drakkar runs no agents without the default agent's definition")
        }
        let all = AgentKind.agents.compactMap { byKind[$0] }
        var seen = Set<String>()
        self.agents = byKind
        self.defaultAgent = defaultAgent
        registry = AgentRegistry(all.map(\.profile))
        sessionVariables = all.map(\.sessionVariables)
        shellCommands = all.compactMap(\.shellCommand)
        let offered = AgentKind.offered
        flowAgents = all.filter { $0.flowDialect != nil && $0.abilities.contains(.flows) && offered.contains($0.kind) }
            .map(\.kind)
        packedAgents = all.filter { $0.flowDialect != nil }.map(\.kind)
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

    /// How soon the agent of `kind` follows up its own events; the default agent's pace for a kind none describes.
    package func timings(of kind: AgentKind) -> AgentTimings {
        (agents[kind] ?? defaultAgent).timings
    }
}
