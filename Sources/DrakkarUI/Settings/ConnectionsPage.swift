import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation

/// Where a connection stands, as its row and its panel say it.
enum ConnectionStanding: Equatable {
    /// Nobody asked the server yet.
    case unchecked
    case connecting
    case connected
    /// The reason, what to do about it, and the action that does it.
    case failed(reason: String, fix: String, action: ConnectionFix?)
    case needsSignIn
    case waitsForAllow
    /// A plain secret: there is nothing to connect to.
    case plainSecret
}

/// The button of a panel's reason box.
enum ConnectionFix: Equatable {
    case changeSecret(String)
    case trustNewKey
    /// Nobody trusted the server's key yet: the button asks for it.
    case trustServer
}

/// The words of Settings › Connections, worked out from what the store knows.
package enum ConnectionsPage {
    static let noticeOfTools = "Turn on the tools you want in an automation’s Tools tab."
    static let description =
        "What agents and scripts can reach: MCP servers as JSON config, SSH servers and plain secrets. Each one goes to "
        + "the agents of the projects and Scratch it or its folder is bound to; an automation gets what is on in its "
        + "Tools. MCP and SSH are called through Drakkar, so their keys never reach an agent."
    static let emptyTitle = "No connections yet"
    /// The empty list's text; it offers Import only where there is something to import from.
    static func emptyText(importSource: String?) -> String {
        let intro = "A connection is how the agent reaches logs, chats or a server."
        return importSource.map { "\(intro) Add one, or take what \($0) already has." } ?? "\(intro) Add one."
    }
    /// Under the servers' key rows of an SSH connection.
    static func serverKeysHint(_ connection: String) -> String {
        "Each server reaches \(connection) with a key that lives on it. This Mac's key never leaves this Mac, and a "
            + "server's path goes only to that server."
    }

    static let sshHint =
        "Drakkar runs the command with its key, so the agent never sees the key. What the agent may do is limited by "
        + "that server user, for example no sudo and access to logs only."
    package static let renamedTaken = "Couldn’t save: there is already a connection named "
    static let signInReason = "The server asks you to sign in."
    static let signInFix =
        "Drakkar cannot sign in yet. Set a key instead: put it in the config as ${NAME}, for example "
        + "\"headers\": { \"Authorization\": \"Bearer ${CHATS_KEY}\" }. Drakkar then asks for the value and keeps it "
        + "in Keychain."

    /// The rows of the list in the user's order, connections and folders mixed, each folder with what it holds
    /// unless it is collapsed; the name field of a new folder last.
    ///
    /// - Parameters:
    ///   - entries: The connections.
    ///   - layout: The list's order, which names only connections that are there.
    ///   - collapsed: The folders whose connections are hidden.
    ///   - isNamingNew: Whether a new folder's name is being typed.
    /// - Returns: The rows top to bottom.
    static func listRows(
        of entries: [ConnectionEntry],
        layout: ConnectionLayout,
        collapsed: Set<String> = [],
        isNamingNew: Bool = false
    ) -> [ConnectionListRow] {
        let byName = Dictionary(entries.map { ($0.name, $0) }) { first, _ in first }
        var rows: [ConnectionListRow] = []
        for item in layout.order {
            switch item {
            case .connection(let name):
                if let entry = byName[name] { rows.append(.connection(entry, folder: nil)) }
            case .folder(let name):
                let inside = (layout.folders.first { $0.name == name }?.connections ?? []).compactMap { byName[$0] }
                let isExpanded = !collapsed.contains(name)
                rows.append(.folder(name: name, count: inside.count, isExpanded: isExpanded))
                if isExpanded { rows += inside.map { .connection($0, folder: name) } }
            }
        }
        if isNamingNew { rows.append(.newFolder) }
        return rows
    }

    /// Why a folder can't take the name typed, `nil` when it can.
    ///
    /// - Parameters:
    ///   - name: The name as it is kept (``ConnectionFolder/cleanName(_:)``).
    ///   - renaming: The folder renamed, `nil` for a new one.
    ///   - snapshot: The connections and folders there are.
    /// - Returns: The reason under the field.
    static func folderNameProblem(_ name: String, renaming: String?, snapshot: ConnectionsSnapshot) -> String? {
        ConnectionName.folderProblem(
            name,
            renaming: renaming,
            connections: snapshot.shownConnections,
            folders: snapshot.folders.map(\.name)
        )?.description
    }

    /// Why a folder stays when it is deleted: one of its connections can't move up.
    static func removalRefusal(_ connection: String, _ problem: ConnectionNameProblem) -> String {
        if case .connectionExists(let other) = problem {
            return "Its \(connection) would move up next to \(other). Rename one of them first."
        }
        return "Its \(connection) can't move up: \(problem). Rename one of them first."
    }

    /// The version the page shows: what the file holds, or what was allowed when an edit took it out.
    static func version(of entry: ConnectionEntry) -> Connection? {
        entry.shown
    }

    /// The muted line of a row whose connection works.
    static func kindLine(of connection: Connection?) -> String {
        switch connection?.kind {
        case .mcpHTTP: "MCP · URL"
        case .mcpStdio: "MCP · command"
        case .ssh(let server): "SSH · \(server.host)"
        case .secret, nil: "secret"
        }
    }

    /// Where a connection stands.
    ///
    /// - Parameters:
    ///   - entry: The connection.
    ///   - status: How the last check went.
    ///   - missing: The first of its secrets known to have no value.
    ///   - asksToTrustNewKey: Whether its SSH host showed a key other than the one the user trusted.
    /// - Returns: The standing.
    static func standing(
        of entry: ConnectionEntry,
        status: MCPServerStatus?,
        missing: String?,
        asksToTrustNewKey: Bool
    ) -> ConnectionStanding {
        if entry.change != nil { return .waitsForAllow }
        guard let connection = version(of: entry) else { return .unchecked }
        if connection.kind == .secret { return .plainSecret }
        if let missing {
            return .failed(
                reason: "\(missing) has no value yet.",
                fix: "Set it in its row under the config.",
                action: nil
            )
        }
        switch status {
        case nil: return .unchecked
        case .connecting: return .connecting
        case .connected: return .connected
        case .needsSignIn:
            guard let secret = connection.secretNames.first else { return .needsSignIn }
            return .failed(
                reason: "The server answered 401.",
                fix: "The key may be wrong or expired: set a new one.",
                action: .changeSecret(secret)
            )
        case .failed(let text):
            let (reason, fix) = split(text)
            return .failed(
                reason: reason,
                fix: fix ?? defaultFix(for: connection),
                action: asksToTrustNewKey ? .trustNewKey : text == ConnectionsStore.notTrusted ? .trustServer : nil
            )
        }
    }

    /// Splits a failure into what happened and what to do: its first sentence and the rest.
    static func split(_ text: String) -> (reason: String, fix: String?) {
        guard let end = text.range(of: ". ") else { return (text, nil) }
        return (String(text[..<text.index(after: end.lowerBound)]), String(text[end.upperBound...]))
    }

    private static func defaultFix(for connection: Connection) -> String {
        switch connection.kind {
        case .mcpHTTP: "Check \"url\" in the config, or that the server is running."
        case .mcpStdio: "Install the server, or check \"command\" in the config."
        case .ssh: "Check Host, User and Port, and that this key is on the server."
        case .secret: ""
        }
    }

    /// `2 tools`.
    static func toolCount(_ count: Int) -> String {
        "\(count) tool\(count == 1 ? "" : "s")"
    }

    /// `user@host`, with the port unless it is SSH's own.
    static func address(of server: SSHServer) -> String {
        "\(server.user)@\(server.host)\(server.port == 22 ? "" : ":\(server.port)")"
    }

    /// `command npx logs-mcp` and the like: all a connection runs and sends, for the Allow box.
    static func runs(of connection: Connection) -> [ConnectionRunRow] {
        switch connection.kind {
        case .ssh(let server):
            return [
                ConnectionRunRow(label: "server", value: address(of: server)),
                ConnectionRunRow(label: "tool", value: "\(connection.name).exec"),
            ]
        case .mcpHTTP(let server):
            return [ConnectionRunRow(label: "url", value: server.url)] + secretRuns(of: connection)
        case .mcpStdio(let server):
            let line = ([server.command] + server.args).joined(separator: " ")
            return [ConnectionRunRow(label: "command", value: line)] + secretRuns(of: connection)
        case .secret:
            return secretRuns(of: connection)
        }
    }

    private static func secretRuns(of connection: Connection) -> [ConnectionRunRow] {
        connection.secretNames.map { ConnectionRunRow(label: "secret", value: $0) }
    }

    /// The rows of the Allow box: what differs from what was allowed, in its groups, as what was allowed needs no
    /// second look; all a connection removed outside Drakkar ran, as Removed; all it runs without groups when the
    /// difference is not in what it runs, such as its env.
    ///
    /// A value it has one of, such as its command, is its new row alone in Added when it changed.
    static func allowRows(of entry: ConnectionEntry) -> [AllowRow] {
        guard let current = entry.current else {
            return (entry.allowed.map(runs(of:)) ?? []).map { AllowRow($0.text, in: .removed) }
        }
        let now = runs(of: current)
        guard let allowed = entry.allowed else { return now.map { AllowRow($0.text, in: .added) } }
        let was = runs(of: allowed)
        let added = now.filter { !was.contains($0) }
        let replaced = Set(added.map(\.label)).filter { label in
            now.count { $0.label == label } == 1 && was.count { $0.label == label } == 1
        }
        let removed = was.filter { !now.contains($0) && !replaced.contains($0.label) }
        let rows = added.map { AllowRow($0.text, in: .added) } + removed.map { AllowRow($0.text, in: .removed) }
        return rows.isEmpty ? now.map { AllowRow($0.text) } : rows
    }

    /// The head of the Allow box.
    ///
    /// - Parameters:
    ///   - entry: What waits.
    ///   - author: The agent that saved it through Drakkar's tools; `nil` when anything else changed it.
    /// - Returns: The words.
    static func allowHead(of entry: ConnectionEntry, author: AgentChangeAuthor? = nil) -> String {
        if entry.change == .removed {
            return "This connection was removed outside Drakkar. It keeps working until you allow that:"
        }
        if let author {
            let verb = entry.change == .added ? "added" : "changed"
            return "\(author.agent.name) \(verb) this config. It runs only after you allow it:"
        }
        return "This config changed outside Drakkar. It runs only after you allow it:"
    }

    /// Cuts `path` in its middle to `length` characters: its start and its file name stay.
    static func midCut(_ path: String, to length: Int) -> String {
        guard path.count > length else { return path }
        let room = Double(length - 1)
        return "\(path.prefix(Int((room * 0.35).rounded(.up))))…\(path.suffix(Int(room * 0.65)))"
    }
}

/// A row of the list on the left of Settings › Connections.
enum ConnectionListRow: Equatable, Identifiable {
    /// A connection; one in a folder stands a level in.
    case connection(ConnectionEntry, folder: String?)
    /// A folder, with how many connections it holds and whether they show.
    case folder(name: String, count: Int, isExpanded: Bool)
    /// The name field of a new folder.
    case newFolder

    var id: String {
        switch self {
        case .connection(let entry, _): "connection \(entry.name)"
        case .folder(let name, _, _): "folder \(name)"
        case .newFolder: "new folder"
        }
    }
}

/// A line of the Allow box: what a connection runs or sends.
struct ConnectionRunRow: Equatable, Identifiable {
    var label: String
    var value: String

    var id: String { "\(label) \(value)" }
    var text: String { id }
}

/// What the kinds of Add connection read from what was typed.
enum ConnectionForm {
    /// What the pasted JSON gives.
    enum Reading: Equatable {
        case empty
        case problem(ConnectionConfigError)
        /// The servers and the names of the secrets they want.
        case servers([Connection], secrets: [String])
    }

    /// Reads the `mcpServers` JSON typed in Add connection.
    ///
    /// - Parameters:
    ///   - text: The JSON.
    ///   - naming: What a new connection's name is checked against.
    /// - Returns: The servers or why not.
    static func read(_ text: String, naming: ConnectionNaming) -> Reading {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty }
        let servers: [Connection]
        do throws(ConnectionConfigError) {
            servers = try Connection.parseMCPServers(text)
        } catch {
            return .problem(error)
        }
        for server in servers {
            guard let problem = naming.problem(server.name, kind: server.kind) else { continue }
            let isTaken = if case .connectionExists = problem { true } else { false }
            return .problem(
                ConnectionConfigError(
                    message: "Couldn’t add: \(problem)",
                    fix: isTaken
                        ? "Use another name in the JSON, or change that connection in its panel."
                        : "Use another name in the JSON."
                )
            )
        }
        var seen = Set<String>()
        let secrets = servers.flatMap(\.secretNames).filter { seen.insert($0).inserted }
        return .servers(servers, secrets: secrets)
    }

    /// Why the name typed for an SSH connection can't be used, `nil` when it can or is empty.
    static func serverNameProblem(_ name: String, naming: ConnectionNaming) -> ConnectionConfigError? {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let slug = FlowSlug.make(from: name, fallback: "server", reserved: [])
        return takenProblem(naming.problem(slug, kind: .ssh(SSHServer(host: "", user: "", key: .stored))))
    }

    /// Why the name typed for a plain secret can't be used, `nil` when it can or is empty.
    static func secretNameProblem(_ name: String, naming: ConnectionNaming) -> ConnectionConfigError? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        guard SecretReference.isValidName(name) else {
            return ConnectionConfigError(
                message: "Couldn’t add: this name cannot be an env name",
                fix: "Use letters, digits and _."
            )
        }
        return takenProblem(naming.problem(name, kind: .secret))
    }

    private static func takenProblem(_ problem: ConnectionNameProblem?) -> ConnectionConfigError? {
        guard let problem else { return nil }
        return ConnectionConfigError(message: "Couldn’t add: \(problem)", fix: "Use another name.")
    }
}

/// What a new or renamed connection's name is checked against: the other connections and the folders.
struct ConnectionNaming {
    var connections: [Connection] = []
    var folders: [String] = []
    /// The folder a new connection goes to, `nil` for the top level.
    var folder: String?

    /// The connections and folders `snapshot` shows, the connection `renaming` left out.
    init(snapshot: ConnectionsSnapshot, renaming: String? = nil, folder: String? = nil) {
        connections = snapshot.shownConnections.filter { $0.name != renaming }
        folders = snapshot.folders.map(\.name)
        self.folder = folder
    }

    init(connections: [Connection] = [], folders: [String] = [], folder: String? = nil) {
        self.connections = connections
        self.folders = folders
        self.folder = folder
    }

    /// Why `name`, a full name outside a folder and a short one in ``folder``, can't be taken by a connection of
    /// `kind`.
    func problem(_ name: String, kind: ConnectionKind) -> ConnectionNameProblem? {
        ConnectionName.problem(
            naming: ConnectionName.full(name, in: folder),
            kind: kind,
            among: connections,
            folders: folders
        )
    }
}
