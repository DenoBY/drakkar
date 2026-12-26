import DrakkarModel
import Foundation

/// A subcommand of Drakkar's own binary, answered before anything of the app starts.
package enum AutomationCommand: Sendable, Hashable {
    /// The background program: ticks, runs, leaves when nothing runs.
    case scheduleRun
    /// The stdio MCP server of one run.
    case mcpRun(runID: UUID)
    /// A stdio connection, started with its own secrets.
    case mcpLaunch(connection: String)
    /// An SSH connection: an MCP server, or with `exec` one command for a script's `ssh`.
    case mcpSSH(connection: String, exec: String?)
    /// Checks one call of an agent, from standard input, against the commands its automation turned on.
    case commandCheck(AgentCommandCheck)

    /// The result of reading a command line.
    package enum Parsed: Sendable, Hashable {
        /// Not a subcommand: the app starts.
        case app
        case command(AutomationCommand)
        /// A subcommand with wrong arguments; the text says what it takes.
        case invalid(String)
    }

    private static let scheduleRunName = "schedule:run"
    private static let mcpRunName = "mcp:run"
    private static let commandCheckName = "command:check"
    private static let runOption = "--run"
    private static let execOption = "--exec"

    /// The arguments that start it, without the program.
    package var arguments: [String] {
        switch self {
        case .scheduleRun:
            [Self.scheduleRunName]
        case .mcpRun(let runID):
            [Self.mcpRunName, Self.runOption, runID.uuidString.lowercased()]
        case .mcpLaunch(let connection):
            [ConnectionCommand.launch, connection]
        case .mcpSSH(let connection, nil):
            [ConnectionCommand.ssh, connection]
        case .mcpSSH(let connection, let exec?):
            [ConnectionCommand.ssh, connection, Self.execOption, exec]
        case .commandCheck(let check):
            [Self.commandCheckName] + check.arguments
        }
    }

    /// Reads a command line.
    ///
    /// - Parameter arguments: The whole command line, the program first.
    /// - Returns: What to do with it.
    package static func parse(_ arguments: [String]) -> Parsed {
        let rest = Array(arguments.dropFirst())
        guard let name = rest.first else { return .app }
        let values = Array(rest.dropFirst())
        switch name {
        case scheduleRunName:
            return values.isEmpty ? .command(.scheduleRun) : .invalid("usage: \(name)")
        case mcpRunName:
            guard values.count == 2, values[0] == runOption, let id = UUID(uuidString: values[1]) else {
                return .invalid("usage: \(name) \(runOption) <id>")
            }
            return .command(.mcpRun(runID: id))
        case commandCheckName:
            return .command(.commandCheck(AgentCommandCheck(arguments: values)))
        case ConnectionCommand.launch:
            guard values.count == 1, !values[0].hasPrefix("-") else { return .invalid("usage: \(name) <connection>") }
            return .command(.mcpLaunch(connection: values[0]))
        case ConnectionCommand.ssh:
            return ssh(name, values)
        default:
            return .app
        }
    }

    private static func ssh(_ name: String, _ values: [String]) -> Parsed {
        if values.count == 1, !values[0].hasPrefix("-") {
            return .command(.mcpSSH(connection: values[0], exec: nil))
        }
        guard values.count == 3, !values[0].hasPrefix("-"), values[1] == execOption else {
            return .invalid("usage: \(name) <connection> [\(execOption) <command>]")
        }
        return .command(.mcpSSH(connection: values[0], exec: values[2]))
    }
}
