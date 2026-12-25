import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation

/// The words of Settings › Connections, worked out from what the store knows.
package enum ConnectionsPage {
    static let description =
        "MCP servers, SSH servers and secrets for your agents. MCP and SSH keys never reach them."
    static let emptyTitle = "No connections yet"
    static let emptyText = "A connection is how the agent reaches logs, chats or a server."

    package static func countsByKind(_ kinds: [ConnectionKind]) -> String? {
        var ssh = 0
        var mcp = 0
        var secrets = 0
        for kind in kinds {
            switch kind {
            case .ssh: ssh += 1
            case .mcpStdio, .mcpHTTP: mcp += 1
            case .secret: secrets += 1
            }
        }
        let parts = [
            ssh > 0 ? "\(ssh) SSH" : nil,
            mcp > 0 ? "\(mcp) MCP" : nil,
            secrets > 0 ? plural(secrets, "secret") : nil,
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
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
    ///   - waiting: What its MCP server waits for from the user (``waiting(of:asked:needsSignIn:)``), `nil` for nothing.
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
            isWaiting: waiting != nil,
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

    /// Returns what a connection waits for from the user, which its row says under its name in place of its binding.
    ///
    /// `change waits for Allow` for what an agent asks of any; of an MCP server alone, `waits for Allow` or `needs
    /// sign-in`; no test or call colours a row.
    ///
    /// - Parameters:
    ///   - entry: The connection.
    ///   - asked: What an agent asks to change of it.
    ///   - needsSignIn: Whether its server asked for a sign-in the last time anyone talked to it.
    /// - Returns: The words, `nil` while it waits for nothing.
    static func waiting(of entry: ConnectionEntry, asked: ConnectionChange? = nil, needsSignIn: Bool) -> String? {
        switch asked?.kind {
        case .save?: return "change waits for Allow"
        case .delete?: return "removal waits for Allow"
        case .add?, nil: break
        }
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

    /// `command npx logs-mcp` and the like: all a connection runs and sends, for the Allow box.
    static func runs(of connection: Connection) -> [ConnectionRunRow] {
        switch connection.kind {
        case .ssh(let server):
            let key =
                switch server.key {
                case .file(let path): ConnectionRunRow(label: "key", value: path)
                case .stored: ConnectionRunRow(label: "key", value: "in Keychain")
                }
            return [ConnectionRunRow(label: "server", value: server.address()), key]
                + server.machineKeys.sorted { $0.key < $1.key }.map {
                    ConnectionRunRow(label: "key on \($0.key)", value: $0.value)
                }
                + SSHExecTool.toolNames.map { ConnectionRunRow(label: "tool", value: "\(connection.name).\($0)") }
        case .mcpHTTP(let server):
            return [ConnectionRunRow(label: "url", value: server.url)]
                + named("header", server.headers) + secretRuns(of: connection)
        case .mcpStdio(let server):
            let line = ([server.command] + server.args).joined(separator: " ")
            return [ConnectionRunRow(label: "command", value: line)]
                + named("env", server.env) + secretRuns(of: connection)
        case .secret:
            return secretRuns(of: connection)
        }
    }

    private static func named(_ kind: String, _ values: [String: String]) -> [ConnectionRunRow] {
        values.sorted { $0.key < $1.key }.map { ConnectionRunRow(label: "\(kind) \($0.key)", value: $0.value) }
    }

    private static func secretRuns(of connection: Connection) -> [ConnectionRunRow] {
        connection.secretNames.map { ConnectionRunRow(label: "secret", value: $0) }
    }

    /// The rows of the Allow box: what differs from what was allowed, as what was allowed needs no second look; all it
    /// runs without groups when the difference is not in what it runs, such as its environment.
    static func allowRows(of entry: ConnectionEntry) -> [AllowRow] {
        let rows = rows(from: entry.allowed, to: entry.current)
        guard rows.isEmpty, let current = entry.current else { return rows }
        return runs(of: current).map { AllowRow($0.text) }
    }

    static func requestRows(of shown: ShownConnectionRequest) -> [AllowRow] {
        guard let proposed = shown.proposed else { return [] }
        let was = shown.entry.allowed.map(runs(of:)) ?? []
        let byHand = shown.entry.current.map(runs(of:)) ?? []
        let now = runs(of: proposed)
        let undoneByHand = now.filter { was.contains($0) && !byHand.contains($0) }
        let writtenByHand = byHand.filter { !was.contains($0) && !now.contains($0) }
        return rows(from: shown.entry.allowed, to: proposed)
            + undoneByHand.map { AllowRow($0.text, in: .added) }
            + writtenByHand.map { AllowRow($0.text, in: .removed) }
    }

    static func requestNote(of shown: ShownConnectionRequest) -> String? {
        guard shown.request.change.kind == .delete, shown.entry.shown?.secretNames.isEmpty == false else { return nil }
        return "The values of its secrets go once its Undo ends"
    }

    /// What `new` runs besides `old` in Added, and what it no longer runs in Removed.
    ///
    /// A value it has one of, such as its command, is its new row alone in Added when it changed.
    private static func rows(from old: Connection?, to new: Connection?) -> [AllowRow] {
        let now = new.map(runs(of:)) ?? []
        let was = old.map(runs(of:)) ?? []
        let added = now.filter { !was.contains($0) }
        let replaced = Set(added.map(\.label)).filter { label in
            now.count { $0.label == label } == 1 && was.count { $0.label == label } == 1
        }
        let removed = was.filter { !now.contains($0) && !replaced.contains($0.label) }
        return added.map { AllowRow($0.text, in: .added) } + removed.map { AllowRow($0.text, in: .removed) }
    }

    static func allowHead(of entry: ConnectionEntry) -> String {
        entry.change == .removed
            ? "This connection was removed outside Drakkar. It keeps working until you allow that:"
            : "This config changed outside Drakkar. It runs only after you allow it:"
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
    var isWaiting = false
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
