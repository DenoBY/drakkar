import DrakkarCore
import DrakkarState
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The words of Settings › Connections")
struct ConnectionsPageTests {
    private static let keyed = Connection(
        name: "chats",
        kind: .mcpHTTP(MCPHTTPServer(url: "https://chats/mcp", headers: ["A": "Bearer ${CHATS_KEY}"]))
    )
    private static let open = Connection(name: "open", kind: .mcpHTTP(MCPHTTPServer(url: "https://open/mcp")))

    private func entry(_ connection: Connection, allowed: Connection? = nil) -> ConnectionEntry {
        ConnectionEntry(name: connection.name, current: connection, allowed: allowed ?? connection)
    }

    private func standing(
        _ entry: ConnectionEntry,
        _ status: MCPServerStatus?,
        missing: String? = nil,
        newKey: Bool = false
    ) -> ConnectionStanding {
        ConnectionsPage.standing(of: entry, status: status, missing: missing, asksToTrustNewKey: newKey)
    }

    @Test("A server whose key nobody trusted offers to trust it, and says so in words that fit no answer yet")
    func trustServer() {
        let status = MCPServerStatus.failed(reason: ConnectionsStore.notTrusted)
        guard case .failed(let reason, let fix, .trustServer) = standing(entry(Self.open), status) else {
            Issue.record("No button to trust the server")
            return
        }
        #expect(reason == "Not connected: this server's key is not trusted yet.")
        #expect(fix == "Check its fingerprint and trust it to connect.")
    }

    @Test("A server that wants a login asks for a key; one with a key says the key is wrong")
    func signIn() {
        #expect(standing(entry(Self.open), .needsSignIn) == .needsSignIn)
        guard case .failed(let reason, _, .changeSecret("CHATS_KEY")) = standing(entry(Self.keyed), .needsSignIn) else {
            Issue.record("no Change secret")
            return
        }
        #expect(reason == "The server answered 401.")
    }

    @Test("What waits for Allow says so before any check; a missing value before the check's result")
    func priorities() {
        let waiting = entry(Self.keyed, allowed: Self.open)
        #expect(standing(waiting, .connected(tools: [])) == .waitsForAllow)
        guard
            case .failed(let reason, _, nil) = standing(entry(Self.keyed), .connected(tools: []), missing: "CHATS_KEY")
        else {
            Issue.record("no reason")
            return
        }
        #expect(reason == "CHATS_KEY has no value yet.")
        #expect(standing(entry(Connection(name: "S", kind: .secret)), nil) == .plainSecret)
    }

    @Test("A failure splits into what happened and what to do; one sentence gets the kind's advice")
    func failures() {
        guard case .failed(let reason, let fix, _) = standing(entry(Self.open), .failed(reason: "One. Two. Three."))
        else {
            Issue.record("not failed")
            return
        }
        #expect(reason == "One.")
        #expect(fix == "Two. Three.")
        guard case .failed(_, let advice, _) = standing(entry(Self.open), .failed(reason: "The server fell over."))
        else {
            Issue.record("not failed")
            return
        }
        #expect(advice == "Check \"url\" in the config, or that the server is running.")
    }

    @Test("The Allow box's head names the agent that saved it, and says outside Drakkar for anything else")
    func allowHead() {
        let was = Connection(name: "logs", kind: .mcpHTTP(MCPHTTPServer(url: "https://a.example")))
        let now = Connection(name: "logs", kind: .mcpHTTP(MCPHTTPServer(url: "https://b.example")))
        let then = "It runs only after you allow it:"
        let author = AgentChangeAuthor(agent: .claude, place: "Scratch", savedAt: Date())
        let changed = ConnectionEntry(name: "logs", current: now, allowed: was)
        let added = ConnectionEntry(name: "logs", current: now, allowed: nil)
        #expect(ConnectionsPage.allowHead(of: changed, author: author) == "claude changed this config. \(then)")
        #expect(ConnectionsPage.allowHead(of: added, author: author) == "claude added this config. \(then)")
        #expect(ConnectionsPage.allowHead(of: changed) == "This config changed outside Drakkar. \(then)")
    }

    @Test("The Allow box shows only what changed: a new value in Added, a secret gone in Removed")
    func allowRows() {
        let was = Connection(
            name: "logs",
            kind: .mcpStdio(MCPStdioServer(command: "npx", args: ["logs"], env: ["T": "${T}", "U": "${U}"]))
        )
        let now = Connection(
            name: "logs",
            kind: .mcpStdio(MCPStdioServer(command: "npx", args: ["logs@2"], env: ["T": "${T}"]))
        )
        let rows = ConnectionsPage.allowRows(of: ConnectionEntry(name: "logs", current: now, allowed: was))
        #expect(rows == [.init("command npx logs@2", in: .added), .init("secret U", in: .removed)])
        let added = ConnectionsPage.allowRows(of: ConnectionEntry(name: "logs", current: now, allowed: nil))
        #expect(added == [.init("command npx logs@2", in: .added), .init("secret T", in: .added)])
    }

    @Test("A connection removed outside Drakkar shows all it ran in Removed")
    func allowRowsRemoved() {
        let was = Connection(name: "chats", kind: .mcpHTTP(MCPHTTPServer(url: "https://chats/mcp")))
        let ssh = Connection(
            name: "prod",
            kind: .ssh(SSHServer(host: "logs.example.com", user: "deploy", key: .stored))
        )
        #expect(
            ConnectionsPage.allowRows(of: ConnectionEntry(name: "chats", current: nil, allowed: was))
                == [.init("url https://chats/mcp", in: .removed)]
        )
        #expect(
            ConnectionsPage.allowRows(of: ConnectionEntry(name: "prod", current: nil, allowed: ssh))
                == [.init("server deploy@logs.example.com", in: .removed), .init("tool prod.exec", in: .removed)]
        )
    }

    @Test("Only env changed, which the box does not list: all the config runs, without groups")
    func allowRowsEnvOnly() {
        let was = Connection(
            name: "logs",
            kind: .mcpStdio(MCPStdioServer(command: "npx", args: ["logs"], env: ["T": "${T}"]))
        )
        let now = Connection(
            name: "logs",
            kind: .mcpStdio(MCPStdioServer(command: "npx", args: ["logs"], env: ["T": "${T}", "MODE": "debug"]))
        )
        #expect(
            ConnectionsPage.allowRows(of: ConnectionEntry(name: "logs", current: now, allowed: was))
                == [.init("command npx logs"), .init("secret T")]
        )
    }

    @Test("Add connection reads the JSON: reason, taken name, servers and their secrets")
    func reading() {
        #expect(ConnectionForm.read("  ", taken: []) == .empty)
        guard case .problem(let bad) = ConnectionForm.read("{", taken: []) else {
            Issue.record("no reason")
            return
        }
        #expect(bad.message.hasPrefix("Not valid JSON"))
        let text = #"{"mcpServers": {"chats": {"url": "https://c/mcp", "headers": {"A": "${K}"}}}}"#
        guard case .servers(let servers, let secrets) = ConnectionForm.read(text, taken: []) else {
            Issue.record("no servers")
            return
        }
        #expect(servers.map(\.name) == ["chats"])
        #expect(secrets == ["K"])
        guard case .problem(let taken) = ConnectionForm.read(text, taken: ["chats"]) else {
            Issue.record("the taken name passed")
            return
        }
        #expect(taken.message == "Couldn’t add: there is already a connection named chats")
    }

    @Test("A plain secret's name must be an env name")
    func secretName() {
        #expect(ConnectionForm.secretNameProblem("TOKEN", taken: []) == nil)
        #expect(ConnectionForm.secretNameProblem("two words", taken: [])?.fix == "Use letters, digits and _.")
        #expect(ConnectionForm.secretNameProblem("TOKEN", taken: ["TOKEN"]) != nil)
    }

    @Test("A long key path keeps its start and its file name")
    func cutPath() {
        #expect(ConnectionsPage.midCut("~/.ssh/id", to: 22) == "~/.ssh/id")
        let cut = ConnectionsPage.midCut("~/.ssh/clients/acme/prod-logs-deploy_ed25519", to: 26)
        #expect(cut.count == 26)
        #expect(cut.hasPrefix("~/.ssh/"))
        #expect(cut.hasSuffix("deploy_ed25519"))
    }

    @Test("The list goes servers, SSH, secrets, each by name whatever the case")
    func order() {
        let names = ConnectionsPage.ordered(
            [
                entry(Connection(name: "TOKEN", kind: .secret)),
                entry(Connection(name: "logs", kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))),
                entry(Self.open),
                entry(Self.keyed),
            ]
        )
        .map(\.name)
        #expect(names == ["chats", "open", "logs", "TOKEN"])
    }
}

@MainActor
@Suite("The folders of the list in Settings › Connections")
struct ConnectionFoldersListTests {
    private func entry(_ name: String, kind: ConnectionKind = .mcpHTTP(MCPHTTPServer(url: "https://x/mcp")))
        -> ConnectionEntry
    {
        let connection = Connection(name: name, kind: kind)
        return ConnectionEntry(name: name, current: connection, allowed: connection)
    }

    private func names(_ rows: [ConnectionListRow]) -> [String] {
        rows.map { row in
            switch row {
            case .connection(let entry, let folder): folder.map { "  \(entry.name) in \($0)" } ?? entry.name
            case .folder(let name, let count, let isExpanded): "\(isExpanded ? "▾" : "▸") \(name) \(count)"
            case .newFolder: "new folder"
            }
        }
    }

    @Test("Connections outside folders come first, then the folders by name with what they hold, empty ones too")
    func rows() {
        let entries = [entry("secret-b", kind: .secret), entry("alpha"), entry("bravo"), entry("charlie")]
        let folders = [
            ConnectionFolder(name: "stage", connections: ["charlie", "gone"]),
            ConnectionFolder(name: "Prod", connections: ["secret-b", "bravo"]),
            ConnectionFolder(name: "Empty"),
        ]
        let rows = ConnectionsPage.listRows(of: entries, folders: folders)
        #expect(
            names(rows) == [
                "alpha", "▾ Empty 0", "▾ Prod 2", "  bravo in Prod", "  secret-b in Prod", "▾ stage 1",
                "  charlie in stage",
            ]
        )

        let collapsed = ConnectionsPage.listRows(
            of: entries,
            folders: folders,
            collapsed: ["Prod"],
            isNamingNew: true
        )
        #expect(
            names(collapsed) == ["alpha", "▾ Empty 0", "▸ Prod 2", "▾ stage 1", "  charlie in stage", "new folder"]
        )
        #expect(
            ConnectionsPage.listOrder(of: entries, folders: folders).map(\.name)
                == ["alpha", "bravo", "secret-b", "charlie"]
        )
    }

    @Test("A folder's name another folder has in any case is refused, its own name in another case is not")
    func nameProblem() {
        let folders = [ConnectionFolder(name: "Prod"), ConnectionFolder(name: "Stage")]
        #expect(
            ConnectionsPage.folderNameProblem("prod", renaming: nil, folders: folders)
                == "there is already a folder prod"
        )
        #expect(ConnectionsPage.folderNameProblem("stage", renaming: "Prod", folders: folders) != nil)
        #expect(ConnectionsPage.folderNameProblem("PROD", renaming: "Prod", folders: folders) == nil)
        #expect(ConnectionsPage.folderNameProblem("Dev", renaming: nil, folders: folders) == nil)
    }

    @Test("A row's menu moves it: the folders with its own ticked, New Folder…, and Remove from Folder when in one")
    func moveItems() {
        let folders = [ConnectionFolder(name: "stage"), ConnectionFolder(name: "Prod", connections: ["alpha"])]
        let items = SettingsConnectionsPage.menuItems(
            of: entry("alpha"),
            isUsed: false,
            folders: folders,
            folder: "Prod"
        )
        #expect(
            items.map(\.label) == [
                "Rename", "Test connection", "Move to", "Prod", "stage", "New Folder…", "Remove from Folder", "Delete",
            ]
        )
        #expect(items.filter(\.isCurrent).map(\.label) == ["Prod"])
        #expect(items.first { $0.label == "Move to" }?.isHeader == true)

        let outside = SettingsConnectionsPage.menuItems(of: entry("alpha"), isUsed: false, folders: folders)
        #expect(!outside.contains { $0.label == "Remove from Folder" })
        #expect(outside.filter(\.isCurrent).isEmpty)
    }
}
