import DrakkarCore
import DrakkarModel
import Foundation

/// How Drakkar runs one agent: finds its program, starts its sessions and reads the user's own status line.
///
/// The composition root makes one per agent with what it needs, and the stores take them through
/// ``AgentAdapterSet``; a new agent is a new adapter beside the Claude one.
package protocol AgentAdapter: Sendable {
    /// The agent it runs.
    var kind: AgentKind { get }

    /// Finds the agent's program.
    var locator: any AgentLocator { get }

    /// Writes what the agent's sessions need to report to `endpoint`, such as its hook settings, and
    /// returns the launcher of its sessions.
    ///
    /// - Parameters:
    ///   - endpoint: The running hook server.
    ///   - environment: The environment panes inherit.
    /// - Returns: The launcher that starts sessions reporting to `endpoint`.
    /// - Throws: When what the sessions need could not be written.
    func launcher(for endpoint: HookEndpoint, environment: [String: String]) throws -> any AgentLauncher

    /// How the agent runs flows: its check calls and replies, and its words for Settings › Flows.
    var flowDialect: any FlowDialect { get }

    /// How soon the agent follows up its own events.
    var timings: AgentTimings { get }

    /// How the hook server reads the agent's hooks and answers them.
    var hookDialect: any AgentHookDialect { get }

    /// Reads the command of the user's own status line from the agent's settings.
    ///
    /// - Returns: The command, `nil` when there is none or the agent has no status line.
    func ownStatusLine() async -> String?

    /// Runs the agent once without a terminal, with nothing but what `request` names.
    ///
    /// Ending the iteration stops the run. Files the run needs go into the request's `filesFolder` and go away
    /// with it, however it ends.
    ///
    /// - Parameter request: What the agent gets.
    /// - Returns: What it does as it runs, up to `.finished`. It fails with ``AgentHeadlessRefusal`` before the
    ///   agent starts, or with `ProcessError`, `.timedOut` included.
    func runHeadless(_ request: AgentHeadlessRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error>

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
    /// - Returns: The explanation, `nil` for a code the adapter doesn't know.
    func headlessFailureExplanation(of code: String) -> RunFailureExplanation?

    /// Removes what the agent keeps of one session of a run without a terminal, when its record goes.
    ///
    /// - Parameters:
    ///   - sessionID: The session, as ``AgentHeadlessResult/sessionID`` named it.
    ///   - folder: The folder the run started in.
    ///   - environment: The environment the run had, which can say where the agent keeps its files.
    func removeHeadlessSession(_ sessionID: String, ranIn folder: URL, environment: [String: String]) async

    /// Writes what a session in a terminal needs to go on from a run without a terminal.
    ///
    /// Secrets of the servers stay in those files, owner-only, never in the pane's environment. Whoever asked removes
    /// them when the session ends.
    ///
    /// - Parameter session: What the session gets.
    /// - Returns: The files for ``AgentLaunchProfile/automationSession(tools:files:model:)``.
    /// - Throws: ``AgentHeadlessRefusal``.
    func writeSessionFiles(_ session: AgentSessionRequest) async throws(AgentHeadlessRefusal) -> AgentSessionFiles

    /// Returns the file where the agent keeps the MCP servers the user set up for it, for Import.
    ///
    /// - Parameters:
    ///   - environment: The environment the agent runs with.
    ///   - home: The user's home folder.
    /// - Returns: The path, which may not exist; `nil` for an agent with no such file.
    func connectionsFile(environment: [String: String], home: URL) -> URL?
}

extension AgentAdapter {
    /// An agent without a status line has no line of the user's either.
    package func ownStatusLine() async -> String? { nil }

    /// An agent with no format of its own prints for people.
    package func readableHeadlessLines(of line: Data, servers: Set<String>) -> [RunOutputLine] {
        [RunOutputLine(line.lossyUTF8)]
    }

    /// An agent with no codes of its own explains none.
    package func headlessFailureExplanation(of code: String) -> RunFailureExplanation? { nil }

    /// An agent that keeps nothing per session has nothing to remove.
    package func removeHeadlessSession(_ sessionID: String, ranIn folder: URL, environment: [String: String]) async {}

    /// An agent with no runs without a terminal has none to go on from.
    package func writeSessionFiles(_ session: AgentSessionRequest) async throws(AgentHeadlessRefusal)
        -> AgentSessionFiles
    {
        throw AgentHeadlessRefusal(cause: .filesNotWritten, description: "\(kind.name) can't go on in a terminal.")
    }

    /// An agent that keeps no servers of the user's has nothing to import.
    package func connectionsFile(environment: [String: String], home: URL) -> URL? { nil }
}

/// The agent adapters of a launch, by kind.
package struct AgentAdapterSet: Sendable {
    private let adapters: [AgentKind: any AgentAdapter]
    /// The adapter of ``AgentKind/defaultAgent``, which speaks for agents where no kind is known, such as
    /// on Settings › Flows.
    package let defaultAgent: any AgentAdapter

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
    }

    /// The adapter of an agent, `nil` for a kind none runs.
    package subscript(kind: AgentKind) -> (any AgentAdapter)? {
        adapters[kind]
    }

    /// Every adapter, in the order of ``AgentKind/agents``.
    package var all: [any AgentAdapter] {
        AgentKind.agents.compactMap { adapters[$0] }
    }

    /// How soon the agent of `kind` follows up its own events; the default agent's pace for a kind no
    /// adapter runs.
    package func timings(of kind: AgentKind) -> AgentTimings {
        (adapters[kind] ?? defaultAgent).timings
    }

    /// How the hook server reads each agent's hooks.
    package var hookDialects: AgentHookDialects {
        AgentHookDialects(Dictionary(all.map { ($0.kind, $0.hookDialect) }) { _, later in later })
    }

    /// The words every agent reserves for the skills and agents of its plugins, which no flow name may
    /// start with: a flow is built into each agent's plugin.
    package var reservedFlowNames: [String] {
        var seen = Set<String>()
        return all.flatMap(\.flowDialect.reservedNames).filter { seen.insert($0).inserted }
    }

    /// What any agent runs by itself as it loads a skill's text: a flow is built into each agent's
    /// plugin, so a line waits for Allow when any of them would run something.
    package var flowLoadCommands: any FlowLoadCommands {
        AnyAgentLoadCommands(all.map(\.flowDialect))
    }
}

/// Where an agent's program is.
package enum AgentLocation: Sendable, Hashable {
    case found(URL)
    /// No program; `configuredPath` is the path from Settings when that one is wrong.
    case notFound(configuredPath: String?)
}

/// Finds an agent's program.
package protocol AgentLocator: Sendable {
    /// How the program is looked up, as a pane that found none tells it, such as
    /// `zsh -l -c 'command -v claude'`.
    var lookupDescription: String { get }

    /// Finds the program: the path from Settings when set, otherwise a lookup; a lookup that found it is
    /// cached until `forget()`.
    ///
    /// - Parameter configuredPath: The path from Settings; `~` is expanded.
    /// - Returns: The executable, or why there is none.
    func locate(configuredPath: String?) async -> AgentLocation

    /// Drops the cached lookup, after the user installed the program or changed their shell setup.
    func forget() async

    /// Asks the program for its version, such as `2.1.303`.
    ///
    /// - Parameter program: The executable ``locate(configuredPath:)`` found.
    /// - Returns: The version, `nil` when the program did not tell one.
    func version(of program: URL) async -> String?
}

extension AgentLocator {
    /// A locator that runs no program, such as a fake in a harness, knows no version.
    package func version(of program: URL) async -> String? { nil }
}

/// How an agent starts in a pane; every start names its session, so the pane knows it from the start.
///
/// There is no "continue the latest session" start: an agent would pick a session by itself, possibly
/// one that is live in another pane. `latestResumable(in:sessions:live:open:)` picks one instead.
package enum AgentStart: Sendable, Hashable {
    /// A new session with an id Drakkar chose.
    case new(sessionID: UUID)
    /// A new session that starts with `prompt` already sent.
    case request(sessionID: UUID, prompt: String)
    /// The session `sessionID`, continued under the same id.
    case resume(sessionID: String)
    /// A copy of `sessionID` under the new id `newSessionID`; the original stays as it was.
    case fork(sessionID: String, newSessionID: UUID)

    /// Resumes the most recent session that ran in `directory` and runs nowhere now.
    ///
    /// - Parameters:
    ///   - directory: Working directory of the pane.
    ///   - sessions: Summaries from `SessionStore.sessions(in:)`.
    ///   - live: Running processes from `SessionStore.liveSessions()`.
    ///   - open: Session ids of Drakkar's own panes, running or not.
    /// - Returns: `.resume` of that session, `nil` when there is none. Headless sessions are skipped.
    package static func latestResumable(
        in directory: URL,
        sessions: [SessionSummary],
        live: [AgentPresence],
        open: Set<String>
    ) -> AgentStart? {
        let paths = Set([FilePaths.plainPath(of: directory), FilePaths.realPath(of: directory)])
        let busy = open.union(live.map(\.sessionID))
        let candidates = sessions.filter { session in
            !session.isHeadless && !busy.contains(session.id)
                && !paths.isDisjoint(with: [
                    FilePaths.plainPath(of: session.cwd), FilePaths.realPath(of: session.cwd),
                ])
        }
        return candidates.max { $0.updatedAt < $1.updatedAt }.map { .resume(sessionID: $0.id) }
    }
}

/// The command, environment and folder for a pane running an agent.
package struct AgentLaunch: Sendable, Hashable {
    package var executable: URL
    package var arguments: [String]
    /// Variables to set on top of the app's environment.
    package var environment: [String: String]
    package var workingDirectory: URL
    /// Session id the pane runs.
    package var sessionID: String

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
    ) throws(AgentLaunchError) -> AgentLaunch
}

/// Why an agent cannot be started.
package enum AgentLaunchError: Error, Sendable, Hashable {
    /// The settings of a clean start could not be written, and a regular file would bring Drakkar's tools.
    case cleanSettingsMissing
}

/// What Drakkar gives an agent it starts.
package enum AgentLaunchProfile: Sendable, Hashable {
    /// Drakkar's tools, flows and copies, in the agent's own permission mode.
    case regular
    /// What reports its status to Drakkar and Drakkar's tools, which for this agent hold no workspaces, in
    /// `permissionMode`: no flows, no copies, and otherwise the agent runs as the user's own.
    case clean(permissionMode: AgentPermissionMode)
    /// What a run of an automation had and what reports its status, in the agent's usual permission mode: the session
    /// goes on in a terminal, with the automation's model; `nil` for the agent's default.
    case automationSession(tools: [AgentHeadlessTool], files: AgentSessionFiles, model: String?)
}

/// Where an agent starts in a pane and what it may read besides.
package struct AgentLaunchPlace: Sendable, Hashable {
    /// Working directory; a resumed session must start in the folder it ran in.
    package var directory: URL
    /// The projects a workspace of a folder of several left out, which every start, resumes and forks
    /// included, may read.
    package var additionalDirectories: [URL]
    /// The project's folder of flow plugins; `nil` for none.
    package var pluginFolder: URL?
    /// What Drakkar gives the agent.
    package var profile: AgentLaunchProfile

    package init(
        directory: URL,
        additionalDirectories: [URL] = [],
        pluginFolder: URL? = nil,
        profile: AgentLaunchProfile = .regular
    ) {
        self.directory = directory
        self.additionalDirectories = additionalDirectories
        self.pluginFolder = pluginFolder
        self.profile = profile
    }
}

/// A folder an agent has worked in, from the sessions it keeps.
package struct AgentProject: Sendable, Hashable {
    /// The working directory of the sessions.
    package var folder: URL
    /// Number of sessions.
    package var sessions: Int
    /// When the newest session was last written.
    package var lastActivity: Date

    package init(folder: URL, sessions: Int, lastActivity: Date) {
        self.folder = folder
        self.sessions = sessions
        self.lastActivity = lastActivity
    }
}

/// Lists the folders an agent has worked in.
package protocol AgentProjectFinder: Sendable {
    /// Folders that still exist on disk, most recently active first.
    func projects() async -> [AgentProject]
}

/// Quoting for POSIX shells.
enum ShellQuote {
    /// `word` as one shell word: unchanged when it is safe, single-quoted otherwise.
    static func word(_ word: String) -> String {
        let safe = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./=:@%+,"
        )
        if !word.isEmpty, word.unicodeScalars.allSatisfy(safe.contains) {
            return word
        }
        return "'" + word.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
