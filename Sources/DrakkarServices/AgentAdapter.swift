import DrakkarCore
import DrakkarModel
import Foundation

/// How this Mac runs one agent: finds its program and starts its sessions; what the agent is comes from its
/// ``AgentDefinition``, which a server's host reads too.
///
/// The composition root makes one per agent with what it needs, and the stores take them through
/// ``AgentAdapterSet``; a new agent is a new adapter beside the Claude one.
package protocol AgentAdapter: Sendable {
    /// The agent it runs, as the Mac and a server's host both describe it.
    var agent: any AgentDefinition { get }

    /// Finds the agent's program.
    var locator: any AgentLocator { get }

    /// Writes what the agent's sessions need to report to `endpoint`, such as its hook settings, and
    /// returns the launcher of its sessions.
    ///
    /// - Parameters:
    ///   - endpoint: The running hook server.
    ///   - environment: The environment panes inherit.
    ///   - proxy: The proxy Drakkar sets for this Mac's agents, `nil` for none: the adapter gives it to its agent
    ///     the one way the agent reads it, over the agent's own settings.
    /// - Returns: The launcher that starts sessions reporting to `endpoint`.
    /// - Throws: When what the sessions need could not be written.
    func launcher(
        for endpoint: HookEndpoint,
        environment: [String: String],
        proxy: AgentProxy?
    ) throws -> any AgentLauncher

    /// Writes what a session in a terminal needs to go on from a run without a terminal.
    ///
    /// Secrets of the servers stay in those files, owner-only, never in the pane's environment. Whoever asked removes
    /// them when the session ends.
    ///
    /// - Parameter session: What the session gets.
    /// - Returns: The files for ``AgentLaunchProfile/automationSession(tools:files:model:)``.
    /// - Throws: ``AgentHeadlessRefusal``.
    func writeSessionFiles(_ session: AgentSessionRequest) async throws(AgentHeadlessRefusal) -> AgentOwnValue
}

extension AgentAdapter {
    /// The agent it runs.
    package var kind: AgentKind { agent.kind }

    /// Finds the agent's program and asks it whether it can start.
    ///
    /// - Parameters:
    ///   - configuredPath: The path from Settings.
    ///   - depth: How much to ask.
    /// - Returns: The program, or why it can't start.
    package func check(configuredPath: String?, depth: AgentCheckDepth) async -> AgentCheck {
        let program: URL
        switch await locator.locate(configuredPath: configuredPath) {
        case .notFound(let configuredPath):
            return .unready(.notFound(configuredPath: configuredPath, lookup: locator.lookupDescription))
        case .found(let executable): program = executable
        }
        var found = FoundAgent(program: program)
        if depth == .full || agent.minimumVersion != nil { found.version = await locator.version(of: program) }
        if let minimum = agent.minimumVersion, let version = found.version.flatMap(AgentVersion.release(of:)),
            version < minimum
        {
            return .unready(.tooOld(found, minimum: minimum))
        }
        if depth == .full || !agent.asksToSignIn, await locator.isSignedIn(program) == false {
            return .unready(.signedOut(found))
        }
        return .ready(found)
    }

    /// An agent with no runs without a terminal has none to go on from.
    package func writeSessionFiles(_ session: AgentSessionRequest) async throws(AgentHeadlessRefusal)
        -> AgentOwnValue
    {
        throw AgentHeadlessRefusal(
            cause: .filesNotWritten,
            description: InboxResumeRefusal.noAdapter(agent: kind.displayName).sentence
        )
    }
}

/// The agent adapters of a launch, by kind.
package struct AgentAdapterSet: Sendable {
    private let adapters: [AgentKind: any AgentAdapter]
    /// The adapter of ``AgentKind/defaultAgent``, which speaks for agents where no kind is known, such as
    /// on Settings › Flows.
    package let defaultAgent: any AgentAdapter
    /// The agents the adapters run, as the Mac and a server's host both describe them.
    package let agents: AgentDefinitions

    /// Makes the set; a later adapter of the same kind replaces an earlier one.
    ///
    /// - Precondition: `adapters` holds the adapter of ``AgentKind/defaultAgent``.
    package init(_ adapters: [any AgentAdapter]) {
        let byKind = Dictionary(adapters.map { ($0.kind, $0) }) { _, later in later }
        guard let defaultAgent = byKind[.defaultAgent] else {
            preconditionFailure("Drakkar runs no agents without the default agent's adapter")
        }
        self.adapters = byKind
        self.defaultAgent = defaultAgent
        agents = AgentDefinitions(adapters.map(\.agent))
    }

    /// The adapter of an agent, `nil` for a kind none runs.
    package subscript(kind: AgentKind) -> (any AgentAdapter)? {
        adapters[kind]
    }

    /// Every adapter, in the order of ``AgentKind/agents``.
    package var all: [any AgentAdapter] {
        AgentKind.agents.compactMap { adapters[$0] }
    }
}

extension AgentLocator {
    /// A locator that runs no program, such as a fake in a harness, knows no version.
    package func version(of program: URL) async -> String? { nil }

    /// A stand-in's sign-in is not asked.
    package func isSignedIn(_ program: URL) async -> Bool? { nil }
}

extension AgentSession {
    /// The most recent session that ran in `directory` and runs nowhere now.
    ///
    /// - Parameters:
    ///   - directory: Working directory of the pane.
    ///   - sessions: Summaries from `SessionStore.sessions(in:)`.
    ///   - live: Running processes from `SessionStore.liveSessions()`.
    ///   - open: Session ids of Drakkar's own panes, running or not.
    ///   - asked: Session ids of the conversations about the code, which are no copy's agent.
    ///   - agent: The agent whose session it is, `nil` for any.
    /// - Returns: The session, `nil` when there is none. Headless sessions and ids that are no UUID are skipped.
    package static func latestResumable(
        in directory: URL,
        sessions: [SessionSummary],
        live: [AgentPresence],
        open: Set<String>,
        asked: Set<String> = [],
        of agent: AgentKind? = nil
    ) -> AgentSession? {
        let paths = Set([PathKey.plain(directory), PathKey.real(directory)])
        let busy = open.union(live.map(\.sessionID)).union(asked)
        let candidates = sessions.filter { session in
            !session.isHeadless && !busy.contains(session.id) && (agent == nil || session.agent == agent)
                && !paths.isDisjoint(with: [
                    PathKey.plain(session.cwd), PathKey.real(session.cwd),
                ])
                && AgentStart.resume(sessionID: session.id).namesOnlyUUIDs
        }
        return candidates.max { $0.updatedAt < $1.updatedAt }.map { AgentSession(agent: $0.agent, id: $0.id) }
    }
}

/// The command, environment and folder for a pane running an agent.
package struct AgentLaunch: Sendable, Hashable {
    package var executable: URL
    package var arguments: [String]
    /// Variables to set on top of the app's environment.
    package var environment: [String: String]
    package var workingDirectory: URL
    package var sessionID: String?
    package var liveSourceAddress: String?

    /// The command line for a terminal surface, every word quoted for the shell.
    package var commandLine: String {
        ([executable.path(percentEncoded: false)] + arguments).map(ShellQuote.word).joined(separator: " ")
    }
}

/// Starts one agent's sessions so that they report to one hook endpoint.
package protocol AgentLauncher: Sendable {
    /// Describes how to start the agent in a pane.
    ///
    /// - Parameters:
    ///   - start: New session, resume or fork.
    ///   - program: The agent's executable.
    ///   - agentID: Id of the pane, sent back with every hook event.
    ///   - place: The folder it starts in and what it may read besides.
    /// - Returns: The command, environment and folder for the terminal surface.
    /// - Throws: ``AgentLaunchError`` when what this start needs is missing; a regular start never throws.
    func launch(
        _ start: AgentStart,
        program: URL,
        agentID: String,
        in place: AgentLaunchPlace
    ) async throws(AgentLaunchError) -> AgentLaunch
}

/// Where an agent starts in a pane and what it may read besides.
package struct AgentLaunchPlace: Sendable, Hashable {
    /// Working directory; a resumed session must start in the folder it ran in.
    package var directory: URL
    /// The projects a workspace of a folder of several left out, which every start, resumes and forks
    /// included, may read.
    package var additionalDirectories: [URL]
    package var flowFolders: [URL]
    /// What Drakkar gives the agent.
    package var profile: AgentLaunchProfile
    /// False for a start no person made: nobody would answer in its terminal.
    package var asksTrust: Bool
    /// The plain secrets bound to its project, all of them for Scratch, or those turned on for its automation, by
    /// variable: under everything Drakkar sets.
    package var secrets: [String: String]
    package var model: String?

    package init(
        directory: URL,
        additionalDirectories: [URL] = [],
        flowFolders: [URL] = [],
        profile: AgentLaunchProfile = .regular,
        asksTrust: Bool = false,
        secrets: [String: String] = [:],
        model: String? = nil
    ) {
        self.model = model
        self.asksTrust = asksTrust
        self.secrets = secrets
        self.directory = directory
        self.additionalDirectories = additionalDirectories
        self.flowFolders = flowFolders
        self.profile = profile
    }
}
