import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation

/// The words of Settings › Connections, worked out from what the store knows.
package enum ConnectionsPage {
    static let noticeOfTools = "Turn on the tools you want in an automation’s Tools tab."
    static let description =
        "What agents and scripts can reach: MCP servers as JSON config, SSH servers and plain secrets. Each one goes to "
        + "the agents of the projects it or its folder is bound to, and to Scratch; an automation gets what is on in "
        + "its Tools, of a project only what is bound to that project. MCP and SSH are called through Drakkar, so "
        + "their keys never reach an agent."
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
    static let signInNote = "Each machine signs in on its own."

    /// Under TOOLS before a test listed them: a server that asks for a sign-in lists them once a machine signed in.
    static func toolsHint(waitsForSignIn: Bool) -> String {
        waitsForSignIn ? "Tools appear after you sign in" : "Tools appear after a test"
    }

    /// What a row of SIGN-IN says of its machine: `not signed in`, `signed in`, `offline`.
    static func signInWords(_ state: ConnectionSignInRowState) -> String {
        switch state {
        case .notSignedIn: "not signed in"
        case .waiting: "waiting for the browser…"
        case .signedIn: "signed in"
        case .expired: "sign-in expired"
        case .offline: "offline"
        }
    }

    /// Where a signed-in machine keeps its tokens: `in Keychain`, `kept on dev-1`.
    static func signInPlace(_ machine: SignInMachine) -> String {
        switch machine {
        case .thisMac: "in Keychain"
        case .server(let name): "kept on \(name)"
        }
    }

    /// The link of a row of SIGN-IN.
    static func signInLink(_ action: ConnectionSignInAction) -> String {
        switch action {
        case .signIn: "Sign in…"
        case .cancel: "Cancel"
        case .signOut: "Sign out"
        }
    }

    /// `text` cut around each `${NAME}` in it, which shows in the monospaced font.
    static func codeParts(of text: String) -> [(text: String, isCode: Bool)] {
        var parts: [(text: String, isCode: Bool)] = []
        var rest = text[...]
        while let start = rest.range(of: "${"), let end = rest[start.upperBound...].firstIndex(of: "}") {
            if start.lowerBound > rest.startIndex { parts.append((String(rest[..<start.lowerBound]), false)) }
            let close = rest.index(after: end)
            parts.append((String(rest[start.lowerBound..<close]), true))
            rest = rest[close...]
        }
        if !rest.isEmpty { parts.append((String(rest), false)) }
        return parts
    }

    /// The rows of the list in the user's order, the connections outside folders first, then each folder with what it
    /// holds unless it is collapsed; the name field of a new folder last.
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
        var unfiled: [ConnectionListRow] = []
        var filed: [ConnectionListRow] = []
        for item in layout.order {
            switch item {
            case .connection(let name):
                if let entry = byName[name] { unfiled.append(.connection(entry, folder: nil)) }
            case .folder(let name):
                let inside = (layout.folders.first { $0.name == name }?.connections ?? []).compactMap { byName[$0] }
                let isExpanded = !collapsed.contains(name)
                filed.append(.folder(name: name, count: inside.count, isExpanded: isExpanded))
                if isExpanded { filed += inside.map { .connection($0, folder: name) } }
            }
        }
        return unfiled + filed + (isNamingNew ? [.newFolder] : [])
    }

    /// Returns what a row says: its environment's short name at the right of its first line, under its name whose
    /// agents get it beyond its folder's header or what its MCP server waits for, and on hover what it is and all
    /// whose agents get it.
    ///
    /// - Parameters:
    ///   - connection: The version the page shows, `nil` for none.
    ///   - waiting: What its MCP server waits for from the user (``waiting(of:needsSignIn:)``), `nil` for nothing.
    ///   - own: The projects the connection itself is bound to, as the page names them.
    ///   - folder: Those of its folder, `nil` for a row outside folders.
    /// - Returns: The words.
    static func rowText(
        of connection: Connection?,
        waiting: String?,
        own: [String],
        folder: [String]?
    ) -> ConnectionRowText {
        let reach = (folder ?? []) + own.filter { !(folder ?? []).contains($0) }
        return ConnectionRowText(
            environment: connection?.environment.map(shortName(of:)) ?? "",
            caption: waiting ?? bindingWords(own: own, folder: folder),
            tip: tip(of: connection, reach: reach)
        )
    }

    /// Returns whose agents get the connection beyond what its folder's header says, past two names as `+N`.
    ///
    /// A row outside folders names its own binding, `xyz-bot, xyz-shop +1`, or nothing. A row in a bound folder names
    /// only what it adds, `also radar-reports`, or nothing; one in a folder bound to no one names its projects plainly,
    /// as there is nothing for `also` to add to.
    ///
    /// - Parameters:
    ///   - own: The projects the connection itself is bound to, as the page names them.
    ///   - folder: Those of its folder, `nil` for a row outside folders.
    /// - Returns: The words, empty for none.
    static func bindingWords(own: [String], folder: [String]?) -> String {
        guard let folder else { return ConnectionsStore.chip(own) }
        let added = own.filter { !folder.contains($0) }
        guard !added.isEmpty else { return "" }
        let names = ConnectionsStore.chip(added)
        return folder.isEmpty ? names : "also \(names)"
    }

    /// Returns the short name a row gives an environment: `prod`, `stage`, `test`, `dev`, `local`.
    static func shortName(of environment: ServerEnvironment) -> String {
        switch environment {
        case .production: "prod"
        case .staging: "stage"
        case .testing: "test"
        case .development: "dev"
        case .local: "local"
        }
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

    /// Returns what a row shows on hover: what the connection is and where it goes, `SSH · 198.51.100.2 · production`,
    /// `MCP · npx -y @tracker/mcp`, `secret · in Keychain`; then, on a line of its own, all whose agents get it in
    /// full, `Bound to xyz-bot, xyz-shop, xyz-site`.
    ///
    /// - Parameters:
    ///   - connection: The version the page shows, `nil` for none.
    ///   - reach: The projects whose agents get it, through its folder or its own binding.
    /// - Returns: The words.
    static func tip(of connection: Connection?, reach: [String] = []) -> String {
        let line =
            switch connection?.kind {
            case .mcpHTTP(let server): "MCP · \(server.url)"
            case .mcpStdio(let server): "MCP · \(([server.command] + server.args).joined(separator: " "))"
            case .ssh(let server): "SSH · \(server.host)"
            case .secret, nil: "secret · in Keychain"
            }
        let head = connection?.environment.map { "\(line) · \($0.rawValue)" } ?? line
        return reach.isEmpty ? head : "\(head)\nBound to \(reach.joined(separator: ", "))"
    }

    /// Returns what an MCP server waits for from the user, which its row says under its name in place of its binding.
    ///
    /// `waits for Allow` or `needs sign-in`; no test or call colours a row.
    ///
    /// - Parameters:
    ///   - entry: The connection.
    ///   - needsSignIn: Whether its server asked for a sign-in the last time anyone talked to it.
    /// - Returns: The words, `nil` while it waits for nothing.
    static func waiting(of entry: ConnectionEntry, needsSignIn: Bool) -> String? {
        switch version(of: entry)?.kind {
        case .mcpStdio, .mcpHTTP:
            if entry.change != nil { return "waits for Allow" }
            return needsSignIn ? "needs sign-in" : nil
        case .ssh, .secret, nil:
            return nil
        }
    }

    /// The line beside the test link: what the test found, or the call that failed last.
    ///
    /// - Parameters:
    ///   - shown: What the row shows.
    ///   - passed: The words of a test that got through, as the card or the form puts them.
    ///   - now: The current moment, for how long ago the call was.
    /// - Returns: The words, `nil` before any test.
    static func testLine(_ shown: ConnectionTestShown, passed: (ConnectionTestPass) -> String, now: Date) -> String? {
        switch shown {
        case .none: nil
        case .test(.running): "Connecting…"
        case .test(.passed(let pass)): passed(pass)
        case .test(.failed(let failure)): failure.short
        case .lastCall(let record):
            "Last call failed · \(ago(record.at, now: now)) — \(record.failure?.short ?? "")"
        }
    }

    /// `just now`, `5 min ago`, `today 14:02`: when something was, in the middle of a line.
    static func ago(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        let day = GitFormat.date(date, now: now, calendar: calendar)
        return day.prefix(1).lowercased() + day.dropFirst()
    }

    /// The red box of a failed call: who called and when, what happened; what to do, and that it stays.
    static func lastCallBox(_ record: ConnectionCallRecord, calendar: Calendar = .current) -> (
        title: String, fix: String
    ) {
        let parts = calendar.dateComponents([.hour, .minute], from: record.at)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        // As the caller is named, `claude in radar-reports`: the agent's name is written small.
        let who = record.caller ?? "a call"
        let failure = record.failure
        let stays = "The box stays until a call or a test gets through."
        let fix = failure.map { $0.fix.isEmpty ? stays : "\($0.fix) \(stays)" } ?? stays
        return ("\(who) called it at \(time). \(failure?.detail ?? "")", fix)
    }

    /// `2 tools`.
    static func toolCount(_ count: Int) -> String {
        "\(count) tool\(count == 1 ? "" : "s")"
    }

    /// `user@host`, with the port unless it is SSH's own or `withPort` asks for it.
    static func address(of server: SSHServer, withPort: Bool = false) -> String {
        "\(server.user)@\(server.host)\(server.port == 22 && !withPort ? "" : ":\(server.port)")"
    }

    /// `command npx logs-mcp` and the like: all a connection runs and sends, for the Allow box.
    static func runs(of connection: Connection) -> [ConnectionRunRow] {
        switch connection.kind {
        case .ssh(let server):
            return [ConnectionRunRow(label: "server", value: address(of: server))]
                + SSHExecTool.toolNames.map { ConnectionRunRow(label: "tool", value: "\(connection.name).\($0)") }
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
        if author != nil {
            let verb = entry.change == .added ? "added" : "changed"
            return "An agent \(verb) this config. It runs only after you allow it:"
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

/// What a row of the list on the left of Settings › Connections says.
struct ConnectionRowText: Equatable {
    /// The environment's short name at the right of the first line, empty for none.
    var environment = ""
    /// The second line under the name, empty for a row on one line.
    var caption = ""
    /// What shows on hover.
    var tip = ""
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
