#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The MCP server of one SSH connection, `exec` its one tool, as every machine serves it.
///
/// The Mac runs it with its key in Keychain or a file, a server with the key at the path it has there. The key stays
/// with the machine that runs `ssh`: the agent gets what the command printed.
package enum SSHExecTool {
    /// The time a command may take when the agent gives it none.
    package static let commandLimit = Duration.seconds(600)
    /// The time kept between a command's limit and the agent's: `exec` is silent until the command ends, and the agent
    /// drops a silent call at its limit, so ssh must stop and the agent hear why before that.
    private static let stopMargin = Duration.seconds(60)
    /// The most of a command's output an agent gets back, its end.
    private static let outputLimit = 1 << 20

    /// The keepalives of every `ssh` that runs a command.
    ///
    /// A connection that died while the Mac slept, or the network went, ends about 45 s into awake time with 255,
    /// instead of hanging on a socket nothing answers until the agent's own limit drops the call. The host answers
    /// keepalives for a command that prints nothing, so a slow one stays.
    package static let keepAliveOptions = ["-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"]

    /// What `ssh` writes when the connection broke under a command it had started.
    private static let lostConnectionSigns = [
        "Timeout, server ", "Connection reset by", "Broken pipe", "closed by remote host", "client_loop: ",
    ]

    /// What the agent is told of a command whose connection broke.
    package static let lostConnectionWords =
        "The SSH connection was lost before the command ended, so it may have run only in part. Try again."

    /// The text an agent gets from a command: its output, cut to the end when long, and its status when not 0.
    package static func answer(to result: ProcessResult) -> MCPToolResult {
        var output = (result.stdout + result.stderr)
        if output.count > outputLimit { output = Data(output.suffix(outputLimit)) }
        let text = output.lossyUTF8
        guard result.succeeded else {
            var words = text.isEmpty ? "Exit status \(result.status)." : "\(text)\nExit status \(result.status)."
            if lostConnection(result) { words += "\n\(lostConnectionWords)" }
            return .error(words)
        }
        return MCPToolResult(text: text)
    }

    /// Returns whether `ssh` ended because its connection broke, not because the command failed: it ends with 255
    /// then, and says so on stderr.
    package static func lostConnection(_ result: ProcessResult) -> Bool {
        guard result.status == 255 else { return false }
        let stderr = result.stderrText
        return lostConnectionSigns.contains { stderr.contains($0) }
    }

    /// Returns the most time an agent may give a command, when it drops a tool call silent for `agentIdleLimit`.
    package static func maxCommandLimit(agentIdleLimit: Duration) -> Duration {
        agentIdleLimit - stopMargin
    }

    /// Returns the MCP server of one connection: one tool, `exec`.
    ///
    /// - Parameters:
    ///   - connection: The connection's name.
    ///   - serverVersion: Drakkar's version.
    ///   - agentIdleLimit: How long the agent waits on a tool call that sends nothing before it drops the call.
    ///   - exec: Runs a command on the connection's host within a time, and gives what it printed or why it did not
    ///     run.
    /// - Returns: The responder to serve.
    package static func responder(
        connection: String,
        serverVersion: String,
        agentIdleLimit: Duration,
        exec:
            @escaping @Sendable (_ command: String, _ timeout: Duration) async -> Result<ProcessResult, SSHExecFailure>
    ) -> MCPStdioResponder {
        let most = maxCommandLimit(agentIdleLimit: agentIdleLimit)
        let tool = tool(of: connection, most: most)
        return MCPStdioResponder(
            knownTools: [tool.name],
            serverVersion: serverVersion,
            tools: { [tool] },
            instructions: { nil },
            call: { _, arguments in
                switch command(in: arguments, most: most) {
                case .failure(let refusal): return .error(refusal.description)
                case .success(let asked):
                    switch await exec(asked.command, asked.timeout) {
                    case .success(let result): return answer(to: result)
                    case .failure(let failure): return .error(failure.description)
                    }
                }
            }
        )
    }

    /// The name of the one tool.
    package static let toolName = "exec"

    /// Returns the tool `exec` of `connection`, a command taking at most `most`.
    package static func tool(of connection: String, most: Duration) -> MCPTool {
        let standard = min(commandLimit, most).components.seconds
        let most = Int(most.components.seconds)
        return MCPTool(
            name: toolName,
            description: "Run a command on \(connection) over SSH and get what it prints.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "command": ["type": "string", "description": "The command for the remote shell."],
                    "timeout_seconds": [
                        "type": "integer",
                        "minimum": 1,
                        "maximum": .number(Double(most)),
                        "description": .string(
                            "Seconds before the command is stopped: \(standard) by default, at most \(most). "
                                + "Give more only to a command known to take long, such as a search in large logs."
                        ),
                    ],
                ],
                "required": ["command"],
            ]
        )
    }

    /// Reads the arguments of `exec`: the command and its time, at most `most`.
    ///
    /// - Returns: What to run, or what the agent is told.
    package static func command(
        in arguments: [String: JSONValue],
        most: Duration
    ) -> Result<(command: String, timeout: Duration), SSHExecFailure> {
        guard let command = arguments["command"]?.stringValue, !command.isEmpty else {
            return .failure(SSHExecFailure("command is required."))
        }
        let seconds = Int(most.components.seconds)
        var timeout = min(commandLimit, most)
        if let value = arguments["timeout_seconds"], !value.isNull {
            guard let asked = value.intValue, (1...seconds).contains(asked) else {
                return .failure(
                    SSHExecFailure("timeout_seconds must be a whole number of seconds, from 1 to \(seconds).")
                )
            }
            timeout = .seconds(asked)
        }
        return .success((command, timeout))
    }
}

/// Why a command did not run on an SSH connection's host, in words for the agent and the user.
package struct SSHExecFailure: Error, Sendable, Hashable, CustomStringConvertible {
    package var description: String
    /// Why the host was not reached, as the journal of calls keeps it; `nil` when `ssh` was never tried or reached it.
    package var failure: ConnectionFailure?
    /// Whether `ssh` reached the host, and the command, not the connection, did not end as it should.
    package private(set) var reachedHost = false

    package init(_ description: String, failure: ConnectionFailure? = nil) {
        self.description = description
        self.failure = failure
    }

    /// A command stopped at `timeout`, in the words the agent gets.
    ///
    /// - Parameters:
    ///   - timeout: The time the command had.
    ///   - signInSeconds: How long `ssh` waits for the host before it gives up the sign-in.
    /// - Returns: The failure, its host reached when `ssh` would have given up a sign-in sooner.
    package static func timedOut(after timeout: Duration, signInSeconds: Int) -> SSHExecFailure {
        var failure = SSHExecFailure(SSHExecTool.timedOutWords(after: timeout))
        failure.reachedHost = SSHExecTool.reachedHost(stoppedAt: timeout, signInSeconds: signInSeconds)
        return failure
    }
}

extension SSHExecTool {
    /// What the agent is told of a command stopped at `timeout`.
    package static func timedOutWords(after timeout: Duration) -> String {
        "The command took longer than \(timeout.components.seconds) seconds."
    }

    /// Returns whether a command stopped at `timeout` had reached its host: the command's own slowness, not the
    /// connection's.
    ///
    /// `ssh` gives up a sign-in after `signInSeconds` (`ConnectTimeout`), so a longer limit runs out on a command that
    /// signed in; a shorter one may have run out on the sign-in, which tells nothing either way.
    package static func reachedHost(stoppedAt timeout: Duration, signInSeconds: Int) -> Bool {
        timeout > .seconds(signInSeconds)
    }
}
