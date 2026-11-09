import DrakkarModel

/// The params of `agent.start`: an agent's program as its adapter launches it, which the host runs in a terminal of
/// its own machine.
package struct AgentStartParams: Codable, Hashable, Sendable {
    /// The agent.
    package var agent: AgentKind
    /// The session the program starts, resumes or forks into.
    package var sessionID: String
    /// The folder it starts in.
    package var cwd: String
    /// The program and its arguments, which a session of a server runs.
    package var command: [String]
    /// The same as a command line for a shell, which a surface of this Mac runs.
    package var commandLine: String
    /// Variables the program gets on top of the host's own for a terminal.
    package var environment: [String: String]
    /// The size of the surface that shows it.
    package var size: TerminalSize

    package init(
        agent: AgentKind,
        sessionID: String,
        cwd: String,
        command: [String],
        commandLine: String,
        environment: [String: String],
        size: TerminalSize
    ) {
        self.agent = agent
        self.sessionID = sessionID
        self.cwd = cwd
        self.command = command
        self.commandLine = commandLine
        self.environment = environment
        self.size = size
    }

    /// The terminal the agent runs in.
    package var terminal: TerminalOpenParams {
        TerminalOpenParams(cwd: cwd, command: command, commandLine: commandLine, environment: environment, size: size)
    }
}

extension RPCMethod where Params == AgentStartParams, Result == TerminalLaunch {
    /// Starts an agent in a terminal of the host: a command the surface runs, or a session it attaches to.
    package static var agentStart: Self { Self("agent.start", changesState: true) }
}
