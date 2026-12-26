#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An MCP server a run without a terminal gets; the agent's adapter puts it in that agent's format.
///
/// Its settings may hold secrets, such as an HTTP header's value; the server types print none of them.
package struct AgentMCPServer: Sendable, Hashable {
    /// How the agent reaches the server.
    package enum Transport: Sendable, Hashable {
        case stdio(MCPStdioServer)
        case http(MCPHTTPServer)
    }

    /// The server's name, the first part of its tools' names.
    package var name: String
    package var transport: Transport

    package init(name: String, transport: Transport) {
        self.name = name
        self.transport = transport
    }
}

/// A tool a run without a terminal may use besides reading files and writing its data folder.
package enum AgentHeadlessTool: Sendable, Hashable {
    /// The agent's own way to run commands, the user's tool `bash`.
    case shell
    /// The agent's own way to run commands, for one command with any arguments, such as `git log`.
    case command(String)
    case webSearch
    case webFetch
    /// Agents the agent starts for parts of its work, which get its tools and nothing more.
    case subagents
    /// One tool of one MCP server.
    case mcp(server: String, tool: String)

    /// The name of the agent's own way to run commands among an automation's tools.
    package static let shellName = AutomationToolName.anyCommandName

    /// Reads a tool's name from an automation's settings, such as `bash`, `bash(git log)` or `primrose.logs.search`.
    ///
    /// - Parameters:
    ///   - name: The name; one ``AutomationToolName`` can't read gives `nil`.
    ///   - folders: The folders of the connections, which a server's full name may start with.
    package init?(name: String, folders: Set<String>) {
        switch AutomationToolName(name, folders: folders) {
        case .anyCommand: self = .shell
        case .command(let command): self = .command(command)
        case .webSearch: self = .webSearch
        case .webFetch: self = .webFetch
        case .subagents: self = .subagents
        case .server(let server, let tool): self = .mcp(server: server, tool: tool)
        // A secret is in the environment and the network is a property of the run: neither is a tool of the agent.
        case .network, .secret, nil: return nil
        }
    }

    /// True for the agent's own way to run commands: a run with it goes in the sandbox.
    package var runsCommands: Bool {
        switch self {
        case .shell, .command: true
        case .webSearch, .webFetch, .subagents, .mcp: false
        }
    }

    /// The tool's name among an automation's tools.
    package var name: String {
        let name: AutomationToolName =
            switch self {
            case .shell: .anyCommand
            case .command(let command): .command(command)
            case .webSearch: .webSearch
            case .webFetch: .webFetch
            case .subagents: .subagents
            case .mcp(let server, let tool): .server(name: server, tool: tool)
            }
        return name.name
    }
}

/// What a session in a terminal gets when it goes on from a run without a terminal.
package struct AgentSessionRequest: Sendable, Hashable {
    /// The automation's folder, whose skills are copied: check the folder before this.
    package var folder: URL
    /// The only place the automation may write, inside ``folder``.
    package var dataFolder: URL
    /// A folder for this session's files alone, outside ``folder``: what they hold can be secret.
    package var filesFolder: URL
    package var mcpServers: [AgentMCPServer]
    package var tools: [AgentHeadlessTool]
    package var reachesNetwork: Bool
    package var project: URL?
    /// The model the session goes on with, `nil` for the agent's default.
    package var model: String?
    /// The path of the agent's program from Settings, `nil` or empty to look for it.
    package var configuredProgram: String?

    package init(
        folder: URL,
        dataFolder: URL,
        filesFolder: URL,
        mcpServers: [AgentMCPServer],
        tools: [AgentHeadlessTool] = [],
        reachesNetwork: Bool = false,
        project: URL? = nil,
        model: String? = nil,
        configuredProgram: String? = nil
    ) {
        self.folder = folder
        self.dataFolder = dataFolder
        self.filesFolder = filesFolder
        self.mcpServers = mcpServers
        self.tools = tools
        self.reachesNetwork = reachesNetwork
        self.project = project
        self.model = model
        self.configuredProgram = configuredProgram
    }
}

/// One run of an agent without a terminal.
///
/// The agent starts in ``folder`` and may write only in ``dataFolder``. Of what ``folder`` holds, only the
/// skills in ``skillsFolderName`` load: hooks, servers and settings other files there could bring do not.
package struct AgentHeadlessRequest: Sendable, Hashable {
    /// The name of the folder of skills in ``folder``, each skill a folder of its own.
    package static let skillsFolderName = "skills"

    /// The working directory.
    ///
    /// Its skills are copied when the run starts, so check the folder before it.
    package var folder: URL
    /// The only place the agent may write, inside ``folder``.
    package var dataFolder: URL
    /// A folder for this run's files alone, outside ``folder``: what they hold can be secret.
    ///
    /// It goes away with the run; after a crash, whoever finds it removes it.
    package var filesFolder: URL
    /// The text the agent starts with, of any length and starting with any character.
    package var prompt: String
    /// The session to continue, `nil` for a new one.
    package var resumeSessionID: String?
    package var mcpServers: [AgentMCPServer]
    package var tools: [AgentHeadlessTool]
    package var reachesNetwork: Bool
    /// A folder the agent may read besides ``folder``, `nil` for none.
    package var project: URL?
    /// The model's name for the agent, `nil` for the agent's default.
    package var model: String?
    /// The path of the agent's program from Settings, `nil` or empty to look for it.
    package var configuredProgram: String?
    /// The user's environment, as `ShellEnvironment` read it.
    ///
    /// The agent gets this and ``marks``, nothing else of this process, without what the adapter leaves out:
    /// variables of Drakkar and of a surrounding session, and what reads as a secret.
    package var environment: [String: String]
    /// The plain secrets the automation turned on, by variable, set as they are over ``environment``: the agent may
    /// read them, and so may every program it starts.
    package var secrets: [String: String]
    /// Variables set as they are on top of ``environment``, to tell this run's processes from others'.
    ///
    /// They reach every server the agent starts, so they must hold no secret.
    package var marks: [String: String]
    /// Time limit after which the run is stopped with `ProcessError.timedOut`, `nil` for none.
    package var timeout: Duration?

    package init(
        folder: URL,
        dataFolder: URL,
        filesFolder: URL,
        prompt: String,
        resumeSessionID: String? = nil,
        mcpServers: [AgentMCPServer] = [],
        tools: [AgentHeadlessTool] = [],
        reachesNetwork: Bool = false,
        project: URL? = nil,
        model: String? = nil,
        configuredProgram: String? = nil,
        environment: [String: String],
        secrets: [String: String] = [:],
        marks: [String: String] = [:],
        timeout: Duration? = nil
    ) {
        self.folder = folder
        self.dataFolder = dataFolder
        self.filesFolder = filesFolder
        self.prompt = prompt
        self.resumeSessionID = resumeSessionID
        self.mcpServers = mcpServers
        self.tools = tools
        self.reachesNetwork = reachesNetwork
        self.project = project
        self.model = model
        self.configuredProgram = configuredProgram
        self.environment = environment
        self.secrets = secrets
        self.marks = marks
        self.timeout = timeout
    }
}

/// Runs an agent without a terminal and removes what its sessions left.
package protocol AgentHeadlessRunning: Sendable {
    /// Runs the agent once without a terminal, with nothing but what `request` names.
    ///
    /// Ending the iteration stops the run. Files the run needs go into the request's `filesFolder` and go away
    /// with it, however it ends.
    ///
    /// - Parameter request: What the agent gets.
    /// - Returns: What it does as it runs, up to `.finished`. It fails with ``AgentHeadlessRefusal`` before the
    ///   agent starts, or with `ProcessError`, `.timedOut` included.
    func runHeadless(_ request: AgentHeadlessRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error>

    /// Removes what the agent keeps of one session of a run without a terminal, when its record goes.
    ///
    /// - Parameters:
    ///   - sessionID: The session, as ``AgentHeadlessResult/sessionID`` named it.
    ///   - folder: The folder the run started in.
    ///   - environment: The environment the run had, which can say where the agent keeps its files.
    func removeHeadlessSession(_ sessionID: String, ranIn folder: URL, environment: [String: String]) async
}

/// How a run without a terminal ended.
package struct AgentHeadlessResult: Sendable, Hashable {
    /// The session, for continuing it; `nil` when the agent never named one.
    package var sessionID: String?
    /// Whether it failed: by the agent's own verdict, its exit, or ending without a verdict.
    package var isError: Bool
    /// Why it failed, in words for the person; `nil` when it did not.
    package var failureReason: String?
    /// The agent's own name for the kind of failure, such as an API error's; `nil` when it gave none.
    package var failureCode: String?
    /// The tools the agent asked for and was refused, one name per refusal, named as in ``AgentHeadlessEvent``.
    package var permissionDenials: [String]
    /// What the run spent, `nil` when the agent did not tell.
    package var tokens: AutomationTokens?
    /// The agent's last text.
    package var lastText: String?
    /// The exit code of the program.
    package var exitStatus: Int32

    package init(
        sessionID: String? = nil,
        isError: Bool,
        failureReason: String? = nil,
        failureCode: String? = nil,
        permissionDenials: [String] = [],
        tokens: AutomationTokens? = nil,
        lastText: String? = nil,
        exitStatus: Int32
    ) {
        self.sessionID = sessionID
        self.isError = isError
        self.failureReason = failureReason
        self.failureCode = failureCode
        self.permissionDenials = permissionDenials
        self.tokens = tokens
        self.lastText = lastText
        self.exitStatus = exitStatus
    }
}

/// What a run without a terminal does, as it happens.
///
/// A tool is named as an automation names it, ``AgentHeadlessTool/name`` (a command's tool as
/// ``AgentHeadlessTool/shellName``), or by the agent's own name for a tool of its own that automations don't name.
package enum AgentHeadlessEvent: Sendable, Hashable {
    /// The agent named its session.
    case started(sessionID: String)
    /// The agent said something.
    ///
    /// After ``textDelta(_:)``, it is the whole of what those pieces began, and takes their place.
    case text(String)
    /// A piece of what the agent is saying, before the message is whole: the next ``text(_:)`` takes the place of
    /// every piece since the one before it.
    case textDelta(String)
    /// The agent called a tool; `detail` is the file or command, when there is one.
    case toolUse(name: String, detail: String?)
    /// The agent began to read files, told from the first word of the call: the read itself takes a moment.
    case readingFiles
    case readingEnded
    /// A call of the agent was refused.
    case toolRefused(name: String)
    /// A piece of what the program printed, untouched, for the run's record.
    case output(Data)
    /// The last event of a run that reached its end.
    case finished(AgentHeadlessResult)
}

/// Why a run without a terminal did not start, in words for the person.
package struct AgentHeadlessRefusal: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    /// What stands in the way.
    package enum Cause: Sendable, Hashable {
        case programNotFound
        case versionTooOld
        case versionUnknown
        /// A folder of the request does not exist or is in the wrong place.
        case unusableFolder
        /// A session's or a model's name could be read as an option of the agent's program.
        case unusableValue
        /// A skill's folder holds a link or a special file.
        case unusableSkills
        /// The run's files could not be written.
        case filesNotWritten
        case noSandbox
    }

    package var cause: Cause
    package var description: String

    package init(cause: Cause, description: String) {
        self.cause = cause
        self.description = description
    }
}
