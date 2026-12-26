#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A tool an automation turns on, read from its name in `tools`, such as `bash(git log)` or `logs.search`.
///
/// The agent's own tools have names without a dot, so that none of them can be taken for a connection's tool,
/// whatever the connection is called.
package enum AutomationToolName: Sendable, Hashable {
    /// Any command on this Mac, `bash`.
    case anyCommand
    /// One command with whatever arguments it is given, such as `bash(git log)`.
    case command(String)
    /// Lets commands reach the network, for an agent that closes it to them (``AgentDefinition/automationTools``).
    case network
    case webSearch
    case webFetch
    case subagents
    /// One tool of one server, `<connection>.<tool>` with the connection's full name, such as `primrose.landing.exec`;
    /// Drakkar's own server is named like a connection.
    case server(name: String, tool: String)
    /// A plain secret in the environment of the agent and of the scripts, `secret(<connection>)`, such as
    /// `secret(primrose.DB_PASSWORD)`.
    case secret(String)

    /// The start of the name of ``secret(_:)``, before the connection's.
    package static let secretName = "secret"

    /// The name of ``anyCommand``.
    package static let anyCommandName = "bash"
    package static let networkName = "network"
    package static let webSearchName = "web-search"
    package static let webFetchName = "web-fetch"
    package static let subagentsName = "subagents"

    /// Characters a command may not hold: they would end it, start another one, or read as part of a rule.
    private static let commandStoppers = ScalarSet(charactersIn: "()*;&|`$,<>")

    /// Reads `name` for its form alone; `nil` for a name of nothing, and for a command ``commandProblem(_:)`` refuses.
    ///
    /// A server's tool splits at the first dot here, so it names the right connection only outside folders: what
    /// needs the connection reads with ``init(_:folders:)``.
    package init?(_ name: String) {
        self.init(name, folders: [])
    }

    /// Reads `name`; `nil` for a name of nothing, and for a command ``commandProblem(_:)`` refuses.
    ///
    /// A tool's own name may hold dots, a connection's and a folder's never do, and no connection outside folders is
    /// named like a folder: a first part that is a folder's name takes the next one with it.
    ///
    /// - Parameters:
    ///   - name: The name, such as `primrose.landing.exec`.
    ///   - folders: The folders of the connections.
    package init?(_ name: String, folders: Set<String>) {
        switch name {
        case Self.anyCommandName: self = .anyCommand
        case Self.networkName: self = .network
        case Self.webSearchName: self = .webSearch
        case Self.webFetchName: self = .webFetch
        case Self.subagentsName: self = .subagents
        default:
            if let command = Self.command(in: name) {
                guard Self.commandProblem(command) == nil else { return nil }
                self = .command(command)
                return
            }
            if let secret = Self.secret(in: name) {
                self = .secret(secret)
                return
            }
            guard let server = Self.server(in: name, folders: folders) else { return nil }
            self = server
        }
    }

    /// The tool's name among an automation's tools.
    package var name: String {
        switch self {
        case .anyCommand: Self.anyCommandName
        case .command(let command): "\(Self.anyCommandName)(\(command))"
        case .network: Self.networkName
        case .webSearch: Self.webSearchName
        case .webFetch: Self.webFetchName
        case .subagents: Self.subagentsName
        case .server(let name, let tool): "\(name).\(tool)"
        case .secret(let connection): "\(Self.secretName)(\(connection))"
        }
    }

    /// Returns why `command` can't be the one command a tool allows, `nil` when it can.
    ///
    /// The agent's own rule takes the command as a prefix, so anything that could reach past it is refused.
    package static func commandProblem(_ command: String) -> String? {
        if command.isEmpty { return "names no command" }
        if command.contains(where: \.isNewline) { return "must be one line" }
        if command.first?.isWhitespace == true || command.last?.isWhitespace == true {
            return "must not start or end with a space"
        }
        if command.unicodeScalars.contains(where: commandStoppers.contains) {
            return "must not hold any of ( ) * ; & | ` $ , < >"
        }
        return nil
    }

    /// Returns why `names`, the tools an automation is given, can't be saved; `nil` when they can.
    ///
    /// An automation already saved is read without this: a name it can't use turns nothing on.
    package static func problem(in names: [String]) -> String? {
        for name in names where Self(name) == nil {
            if let command = Self.command(in: name), let problem = commandProblem(command) {
                return "\(name): the command \(problem)."
            }
            return "\(name) is not a tool: use \(anyCommandName), \(anyCommandName)(<command>), \(networkName), "
                + "\(webSearchName), \(webFetchName), \(subagentsName), <connection>.<tool> or \(secretName)(<connection>)."
        }
        let commands = names.filter { if case .command? = Self($0) { true } else { false } }
        if names.contains(anyCommandName), let command = commands.first {
            return "Use either \(anyCommandName) or \(anyCommandName)(<command>), not both: \(anyCommandName) already "
                + "runs any command, \(command) too."
        }
        return nil
    }

    /// The server's tool a name such as `primrose.landing.exec` names, `nil` for none.
    private static func server(in name: String, folders: Set<String>) -> AutomationToolName? {
        guard var dot = name.firstIndex(of: "."), dot != name.startIndex else { return nil }
        if folders.contains(String(name[..<dot])),
            let next = name[name.index(after: dot)...].firstIndex(of: "."),
            next != name.index(after: dot)
        {
            dot = next
        }
        let tool = name[name.index(after: dot)...]
        guard !tool.isEmpty else { return nil }
        return .server(name: String(name[..<dot]), tool: String(tool))
    }

    /// The connection of a name such as `secret(primrose.DB_PASSWORD)`, `nil` for a name of another form.
    private static func secret(in name: String) -> String? {
        let start = "\(secretName)("
        guard name.hasPrefix(start), name.hasSuffix(")"), name.count > start.count + 1 else { return nil }
        let connection = String(name.dropFirst(start.count).dropLast())
        return SyncedConnection.isValidName(connection) ? connection : nil
    }

    /// The command of a name such as `bash(git log)`, `nil` for a name of another form.
    private static func command(in name: String) -> String? {
        let start = "\(anyCommandName)("
        guard name.hasPrefix(start), name.hasSuffix(")"), name.count > start.count else { return nil }
        return String(name.dropFirst(start.count).dropLast())
    }
}

extension AutomationToolName {
    package static func renamed(_ tool: String, by renames: [ConnectionRename]) -> String {
        if case .secret(let secret)? = AutomationToolName(tool),
            let rename = renames.first(where: { $0.from == secret })
        {
            return AutomationToolName.secret(rename.to).name
        }
        guard let rename = renames.first(where: { tool.hasPrefix("\($0.from).") }) else { return tool }
        return "\(rename.to)\(tool.dropFirst(rename.from.count))"
    }
}
