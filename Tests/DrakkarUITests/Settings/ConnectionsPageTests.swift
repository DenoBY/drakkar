import DrakkarCore
import DrakkarModel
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

    @Test("A row's hover reads what the connection is and where it goes; an MCP server says what waits for the user")
    func rowTipsAndWaiting() {
        var ssh = Connection(
            name: "prod",
            kind: .ssh(SSHServer(host: "198.51.100.2", user: "deploy", key: .file("~/.ssh/id_ed25519")))
        )
        #expect(ConnectionsPage.tip(of: ssh) == "SSH · 198.51.100.2")
        ssh.environment = .production
        #expect(ConnectionsPage.tip(of: ssh) == "SSH · 198.51.100.2 · production")
        #expect(ConnectionsPage.tip(of: Self.open) == "MCP · https://open/mcp")
        let stdio = Connection(name: "t", kind: .mcpStdio(MCPStdioServer(command: "npx", args: ["-y", "@t/mcp"])))
        #expect(ConnectionsPage.tip(of: stdio) == "MCP · npx -y @t/mcp")
        #expect(ConnectionsPage.tip(of: Connection(name: "S", kind: .secret)) == "secret · in Keychain")
        let reach = ["xyz-bot", "xyz-shop", "xyz-site"]
        #expect(
            ConnectionsPage.tip(of: ssh, reach: reach)
                == "SSH · 198.51.100.2 · production\nBound to xyz-bot, xyz-shop, xyz-site"
        )

        #expect(ConnectionsPage.waiting(of: entry(ssh), needsSignIn: true) == nil)
        #expect(ConnectionsPage.waiting(of: entry(Self.open), needsSignIn: false) == nil)
        #expect(ConnectionsPage.waiting(of: entry(Self.open), needsSignIn: true) == "needs sign-in")
        let waiting = entry(Self.keyed, allowed: Self.open)
        #expect(ConnectionsPage.waiting(of: waiting, needsSignIn: true) == "waits for Allow")
        let removal = ConnectionChange(connection: ssh.name, kind: .delete)
        #expect(ConnectionsPage.waiting(of: entry(ssh), asked: removal, needsSignIn: true) == "removal waits for Allow")
        let change = ConnectionChange(connection: ssh.name, kind: .save(ssh))
        #expect(ConnectionsPage.waiting(of: entry(ssh), asked: change, needsSignIn: false) == "change waits for Allow")
    }

    @Test("A row of SIGN-IN says where its machine stands, where it keeps a sign-in and what its link does")
    func signInWords() {
        #expect(ConnectionsPage.signInWords(.notSignedIn) == "not signed in")
        #expect(ConnectionsPage.signInWords(.waiting(browser: nil)) == "waiting for the browser…")
        #expect(ConnectionsPage.signInWords(.signedIn(at: Date())) == "signed in")
        #expect(ConnectionsPage.signInWords(.expired) == "sign-in expired")
        #expect(ConnectionsPage.signInWords(.offline) == "offline")
        #expect(ConnectionsPage.signInPlace(.thisMac) == "in Keychain")
        #expect(ConnectionsPage.signInPlace(.server("dev-1")) == "kept on dev-1")
        #expect([.signIn, .cancel, .signOut].map(ConnectionsPage.signInLink) == ["Sign in…", "Cancel", "Sign out"])
        #expect(ConnectionsPage.toolsHint(waitsForSignIn: true) == "Tools appear after you sign in")
        #expect(ConnectionsPage.toolsHint(waitsForSignIn: false) == "Tools appear after a test")
    }

    @Test("A sign-in box sets each ${NAME} of its words apart")
    func codeParts() {
        let parts = ConnectionsPage.codeParts(of: "use a key: put it in the config as ${NAME}.")
        #expect(parts.map(\.text) == ["use a key: put it in the config as ", "${NAME}", "."])
        #expect(parts.map(\.isCode) == [false, true, false])
        #expect(ConnectionsPage.codeParts(of: "Sign in again.").map(\.isCode) == [false])
        #expect(ConnectionsPage.codeParts(of: "an open ${ brace").map(\.text) == ["an open ${ brace"])
    }

    @Test("A row outside folders names its own binding, or nothing when it is bound to no one")
    func topLevelBinding() {
        #expect(ConnectionsPage.bindingWords(own: ["xyz-shop", "xyz-bot"], folder: nil) == "xyz-shop, xyz-bot")
        #expect(ConnectionsPage.bindingWords(own: ["radar-reports"], folder: nil) == "radar-reports")
        #expect(ConnectionsPage.bindingWords(own: [], folder: nil) == "")
    }

    @Test("Past two projects a row names the first two and +N, never cut short")
    func shortenedBinding() {
        let three = ["xyz-bot", "xyz-shop", "xyz-site"]
        #expect(ConnectionsPage.bindingWords(own: three, folder: nil) == "xyz-bot, xyz-shop +1")
        #expect(ConnectionsPage.bindingWords(own: three + ["xyz-admin"], folder: []) == "xyz-bot, xyz-shop +2")
        let added = ConnectionsPage.bindingWords(own: ["Primrose"] + three, folder: ["Primrose"])
        #expect(added == "also xyz-bot, xyz-shop +1")
        #expect(!added.contains("…"))
    }

    @Test("A row in a bound folder names only what it adds, as also …; nothing when its folder says it all")
    func boundFolderBinding() {
        #expect(ConnectionsPage.bindingWords(own: [], folder: ["Primrose"]) == "")
        #expect(ConnectionsPage.bindingWords(own: ["Primrose"], folder: ["Primrose"]) == "")
        let added = ConnectionsPage.bindingWords(own: ["Primrose", "radar-reports"], folder: ["Primrose"])
        #expect(added == "also radar-reports")
        #expect(ConnectionsPage.bindingWords(own: ["Shop"], folder: ["Primrose"]) == "also Shop")
    }

    @Test("A plain secret's words: Scratch's agents get it bound or not, with the projects bound")
    func secretWords() {
        let unbound = ConnectionBindingWords.secret(env: "DB_PASSWORD", names: [])
        #expect(
            unbound.line
                == "Not bound: only Scratch's agents get it, and an automation of no project that turns it on in its "
                + "Tools. They start with $DB_PASSWORD in their environment and can read it, and so do the "
                + "automation's Run first and Run after scripts."
        )
        #expect(unbound.quiet == nil)
        let bound = ConnectionBindingWords.secret(env: "DB_PASSWORD", names: ["Primrose"])
        #expect(
            bound.line
                == "Agents of Primrose and Scratch start with $DB_PASSWORD in their environment and can read it; "
                + "agents already running get it after a restart."
        )
        let scripts = "and so do its Run first and Run after scripts."
        #expect(
            bound.quiet == "An automation of Primrose or of no project gets it when it is on in its Tools, \(scripts)"
        )
    }

    @Test("A plain secret Claude Code keeps for itself says Scratch doesn't get it")
    func signInSecretWords() {
        let notScratch = "Scratch doesn't get it: it would change how Claude Code signs in, works or connects."
        let unbound = ConnectionBindingWords.secret(env: "ANTHROPIC_API_KEY", names: [])
        #expect(
            unbound.line
                == "Not bound: only an automation of no project that turns it on in its Tools gets it. It starts "
                + "with $ANTHROPIC_API_KEY in its environment and can read it, and so do its Run first and Run "
                + "after scripts."
        )
        #expect(unbound.quiet == notScratch)
        let bound = ConnectionBindingWords.secret(env: "HTTPS_PROXY", names: ["Primrose", "Shop"])
        #expect(bound.line.hasPrefix("Agents of Primrose and Shop start with $HTTPS_PROXY"))
        #expect(bound.quiet?.hasSuffix(notScratch) == true)
    }

    @Test("An MCP server's or an SSH host's words and a folder's name Scratch beside the projects")
    func callAndFolderWords() {
        #expect(
            ConnectionBindingWords.call(key: "the key", names: [])
                == "Not bound: only Scratch's agents and automations of no project that turn it on call it, through "
                + "Drakkar with connection_call; the key never reaches them."
        )
        #expect(
            ConnectionBindingWords.call(key: nil, names: ["Primrose"])
                == "Agents of Primrose and Scratch call it through Drakkar with connection_call. An automation of Primrose "
                + "or of no project calls it when it is on in its Tools."
        )
        #expect(
            ConnectionBindingWords.folder(names: []).line
                == "Not bound: goes to Scratch and to the projects each connection is bound to. Automations of those "
                + "projects or of no project get what they turn on."
        )
        let folder = ConnectionBindingWords.folder(names: ["Primrose"])
        let everything = "Everything in it, including connections added later, goes to agents of Primrose and Scratch:"
        #expect(folder.line.hasPrefix(everything))
        #expect(
            folder.quiet
                == "A connection in it can add projects of its own; to keep one from Primrose, move it out of the "
                + "folder."
        )
        let signIn = ConnectionBindingWords.folder(names: ["Primrose"], keptFromScratch: ["ANTHROPIC_API_KEY"])
        #expect(signIn.line == folder.line)
        #expect(
            signIn.quiet?.hasSuffix(
                "Scratch doesn't get ANTHROPIC_API_KEY: it would change how Claude Code signs in, works or connects."
            ) == true
        )
        #expect(ConnectionBindingWords.folder(names: [], keptFromScratch: ["A_KEY"]).quiet != nil)
    }

    @Test("What a folder holds is counted by kind: SSH, MCP, secrets; kinds with none and an empty folder say nothing")
    func folderHolds() {
        let ssh = ConnectionKind.ssh(SSHServer(host: "example.com", user: "deploy", key: .file("~/.ssh/id_ed25519")))
        let http = ConnectionKind.mcpHTTP(MCPHTTPServer(url: "https://example.com/mcp"))
        let stdio = ConnectionKind.mcpStdio(MCPStdioServer(command: "npx"))
        #expect(ConnectionsPage.countsByKind([.secret, ssh, http, ssh, stdio, ssh, ssh]) == "4 SSH, 2 MCP, 1 secret")
        #expect(ConnectionsPage.countsByKind([.secret, .secret]) == "2 secrets")
        #expect(ConnectionsPage.countsByKind([]) == nil)
    }

    @Test("Bound to all projects, the words say every project and that later ones get it; a secret, that they read it")
    func everyProjectWords() {
        let every = [ConnectionsStore.everyProject]
        #expect(
            ConnectionBindingWords.call(key: nil, names: every)
                == "Agents of every project and Scratch call it through Drakkar with connection_call. Projects added "
                + "later get it too. An automation of every project or of no project calls it when it is on in its "
                + "Tools."
        )
        let secret = ConnectionBindingWords.secret(env: "NPM_TOKEN", names: every).line
        #expect(secret.hasPrefix("Agents of every project and Scratch start with $NPM_TOKEN in their environment and"))
        #expect(secret.contains("can read it") && secret.hasSuffix("Projects added later get it too."))
        #expect(ConnectionBindingWords.folder(names: every).quiet?.hasPrefix("Projects added later get it too") == true)
    }

    @Test("Two secrets of one variable: a line for the projects bound to both, and one for Scratch")
    func clashWords() {
        #expect(
            ConnectionBindingWords.clash(with: "ops.TOKEN", env: "TOKEN", names: ["Primrose"], scratch: true) == [
                "Agents of Primrose get neither this nor ops.TOKEN: both go in TOKEN. Rename one, or bind them apart.",
                "Scratch gets neither this nor ops.TOKEN: both go in TOKEN. Rename one.",
            ]
        )
        #expect(ConnectionBindingWords.clash(with: "ops.TOKEN", env: "TOKEN", names: [], scratch: false).isEmpty)
    }

    @Test("A row in a folder bound to no one names its projects plainly, with no also")
    func unboundFolderBinding() {
        #expect(ConnectionsPage.bindingWords(own: ["xyz-shop", "xyz-bot"], folder: []) == "xyz-shop, xyz-bot")
        #expect(ConnectionsPage.bindingWords(own: ["xyz-bot"], folder: []) == "xyz-bot")
        #expect(ConnectionsPage.bindingWords(own: [], folder: []) == "")
    }

    @Test("A row's first line names its environment short; the second its binding, on one line when there is none")
    func rowText() {
        let short = ServerEnvironment.allCases.map(ConnectionsPage.shortName(of:))
        #expect(short == ["local", "dev", "test", "stage", "prod"])
        var ssh = Connection(name: "xyz.server2", kind: .ssh(SSHServer(host: "198.51.100.5", user: "d", key: .stored)))
        ssh.environment = .production
        let top = ConnectionsPage.rowText(of: ssh, waiting: nil, own: ["xyz-bot", "xyz-shop", "xyz-site"], folder: nil)
        #expect(top.environment == "prod")
        #expect(top.caption == "xyz-bot, xyz-shop +1")
        #expect(top.tip == "SSH · 198.51.100.5 · production\nBound to xyz-bot, xyz-shop, xyz-site")

        let alone = ConnectionsPage.rowText(of: ssh, waiting: nil, own: [], folder: ["Primrose"])
        #expect(
            alone
                == ConnectionRowText(
                    environment: "prod",
                    caption: "",
                    tip: "SSH · 198.51.100.5 · production\nBound to Primrose"
                )
        )
        let also = ConnectionsPage.rowText(
            of: ssh,
            waiting: nil,
            own: ["Primrose", "radar-reports"],
            folder: ["Primrose"]
        )
        #expect(also.caption == "also radar-reports")
        #expect(also.tip.hasSuffix("\nBound to Primrose, radar-reports"))

        let secret = ConnectionsPage.rowText(
            of: Connection(name: "TOKEN", kind: .secret),
            waiting: nil,
            own: [],
            folder: nil
        )
        #expect(secret == ConnectionRowText(environment: "", caption: "", tip: "secret · in Keychain"))
    }

    @Test("What an MCP server waits for takes the second line in place of its projects, which stay on hover")
    func waitingRowText() {
        let row = ConnectionsPage.rowText(of: Self.open, waiting: "waits for Allow", own: ["xyz-shop"], folder: nil)
        #expect(
            row
                == ConnectionRowText(
                    environment: "",
                    caption: "waits for Allow",
                    isWaiting: true,
                    tip: "MCP · https://open/mcp\nBound to xyz-shop"
                )
        )
        let signIn = ConnectionsPage.rowText(of: Self.open, waiting: "needs sign-in", own: [], folder: ["Primrose"])
        #expect(signIn.caption == "needs sign-in")
        #expect(signIn.tip == "MCP · https://open/mcp\nBound to Primrose")
    }

    @Test("The test row reads Connecting…, what the test found, or the last call that failed and how long ago")
    func testLines() {
        let now = Date()
        func line(_ shown: ConnectionTestShown) -> String? {
            ConnectionsPage.testLine(shown, passed: \.words, now: now)
        }
        #expect(line(.none) == nil)
        #expect(line(.test(.running)) == "Connecting…")
        #expect(line(.test(.passed(.connected(seconds: 0.42)))) == "Connected · 0.4 s")
        #expect(line(.test(.passed(.started(tools: 14)))) == "Started · 14 tools")
        #expect(line(.test(.failed(.keyChanged))) == "Server key changed")
        let place = ConnectionFailure.SSHPlace(user: "j.novak", host: "192.0.2.10", port: 2222, key: "~/.ssh/id_rsa")
        let record = ConnectionCallRecord(
            at: now.addingTimeInterval(-300),
            failure: .timedOut(place, seconds: 15),
            caller: "claude in radar-reports"
        )
        #expect(line(.lastCall(record)) == "Last call failed · 5 min ago — Timed out after 15 s")
        let box = ConnectionsPage.lastCallBox(record)
        #expect(box.title.hasPrefix("claude in radar-reports called it at "))
        #expect(box.title.hasSuffix("Timed out: 192.0.2.10:2222 did not answer in 15 s."))
        #expect(box.fix.hasSuffix("The box stays until a call or a test gets through."))
    }

    @Test("The Allow box's head says the file changed outside Drakkar")
    func allowHead() {
        let was = Connection(name: "logs", kind: .mcpHTTP(MCPHTTPServer(url: "https://a.example")))
        let now = Connection(name: "logs", kind: .mcpHTTP(MCPHTTPServer(url: "https://b.example")))
        let then = "It runs only after you allow it:"
        let changed = ConnectionEntry(name: "logs", current: now, allowed: was)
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
        #expect(
            rows == [
                .init("command npx logs@2", in: .added), .init("env U ${U}", in: .removed),
                .init("secret U", in: .removed),
            ]
        )
        let added = ConnectionsPage.allowRows(of: ConnectionEntry(name: "logs", current: now, allowed: nil))
        #expect(
            added == [
                .init("command npx logs@2", in: .added), .init("env T ${T}", in: .added), .init("secret T", in: .added),
            ]
        )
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
                == [
                    .init("server deploy@logs.example.com", in: .removed), .init("key in Keychain", in: .removed),
                    .init("tool prod.exec", in: .removed),
                    .init("tool prod.download", in: .removed), .init("tool prod.upload", in: .removed),
                ]
        )
    }

    @Test("An SSH host allowed before its file tools came waits for no Allow; a new host shows them all in Added")
    func allowRowsSSHTools() {
        let server = SSHServer(host: "logs.example.com", user: "deploy", key: .stored)
        let allowed = Connection(name: "prod", kind: .ssh(server))
        let entry = ConnectionEntry(name: "prod", current: allowed, allowed: allowed)
        #expect(entry.change == nil)
        #expect(
            ConnectionsPage.allowRows(of: ConnectionEntry(name: "prod", current: allowed, allowed: nil))
                == [
                    .init("server deploy@logs.example.com", in: .added), .init("key in Keychain", in: .added),
                    .init("tool prod.exec", in: .added),
                    .init("tool prod.download", in: .added), .init("tool prod.upload", in: .added),
                ]
        )
        var moved = server
        moved.host = "logs2.example.com"
        let now = Connection(name: "prod", kind: .ssh(moved))
        let changed = ConnectionEntry(name: "prod", current: now, allowed: allowed)
        #expect(ConnectionsPage.allowRows(of: changed) == [.init("server deploy@logs2.example.com", in: .added)])
    }

    @Test("A change of only env shows as its row; one of the environment alone shows all the config runs, plain")
    func allowRowsEnvOnly() {
        let was = Connection(
            name: "logs",
            kind: .mcpStdio(MCPStdioServer(command: "npx", args: ["logs"], env: ["T": "${T}"]))
        )
        var now = Connection(
            name: "logs",
            kind: .mcpStdio(MCPStdioServer(command: "npx", args: ["logs"], env: ["T": "${T}", "MODE": "debug"]))
        )
        #expect(
            ConnectionsPage.allowRows(of: ConnectionEntry(name: "logs", current: now, allowed: was))
                == [.init("env MODE debug", in: .added)]
        )
        now = was
        now.environment = .production
        #expect(
            ConnectionsPage.allowRows(of: ConnectionEntry(name: "logs", current: now, allowed: was))
                == [.init("command npx logs"), .init("env T ${T}"), .init("secret T")]
        )
    }

    @Test("An agent's request shows what differs from what works: headers and a key's file too; a deletion no rows")
    func requestRows() {
        func shown(_ now: Connection?, over was: Connection?, _ kind: ConnectionChange.Kind) -> ShownConnectionRequest {
            let author = AgentChangeAuthor(agent: .claude, place: "shop · main", savedAt: Date())
            let name = now?.name ?? was?.name ?? ""
            return ShownConnectionRequest(
                ConnectionRequest(by: author, ConnectionChange(connection: name, kind: kind)),
                over: ConnectionEntry(name: name, current: was ?? now, allowed: was)
            )
        }
        func http(_ key: String) -> Connection {
            let server = MCPHTTPServer(url: "https://a.example", headers: ["Authorization": "Bearer ${\(key)}"])
            return Connection(name: "logs", kind: .mcpHTTP(server))
        }
        #expect(
            ConnectionsPage.requestRows(of: shown(http("B"), over: http("A"), .save(http("B")))) == [
                .init("header Authorization Bearer ${B}", in: .added), .init("secret B", in: .added),
            ]
        )
        var editedByHand = shown(http("B"), over: http("A"), .save(http("B")))
        editedByHand.entry.current = http("MINE")
        #expect(
            ConnectionsPage.requestRows(of: editedByHand).filter { $0.group == .removed } == [
                .init("header Authorization Bearer ${MINE}", in: .removed), .init("secret MINE", in: .removed),
            ]
        )
        var removedByHand = shown(http("A"), over: http("A"), .save(http("A")))
        removedByHand.entry.current = nil
        #expect(ConnectionsPage.requestRows(of: removedByHand).map(\.group) == [.added, .added, .added])
        let deletion = shown(nil, over: http("A"), .delete)
        #expect(ConnectionsPage.requestRows(of: deletion).isEmpty)
        #expect(ConnectionsPage.requestNote(of: deletion) == "The values of its secrets go once its Undo ends")

        func box(_ key: SSHServer.Key) -> Connection {
            Connection(name: "box", kind: .ssh(SSHServer(host: "h", user: "u", key: key)))
        }
        let filed = box(.file("~/.ssh/deploy"))
        #expect(
            ConnectionsPage.requestRows(of: shown(filed, over: box(.stored), .save(filed)))
                == [.init("key ~/.ssh/deploy", in: .added)]
        )
        #expect(ConnectionsPage.requestRows(of: shown(filed, over: nil, .add(filed))).count == 5)
    }

    @Test("A long key path keeps its start and its file name")
    func cutPath() {
        #expect(ConnectionsPage.midCut("~/.ssh/id", to: 22) == "~/.ssh/id")
        let cut = ConnectionsPage.midCut("~/.ssh/clients/acme/prod-logs-deploy_ed25519", to: 26)
        #expect(cut.count == 26)
        #expect(cut.hasPrefix("~/.ssh/"))
        #expect(cut.hasSuffix("deploy_ed25519"))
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

    @Test("Rows outside folders come first, then each folder with what it holds while open; new folder field last")
    func rows() {
        let entries = [entry("secret-b", kind: .secret), entry("alpha"), entry("bravo"), entry("charlie")]
        let layout = ConnectionLayout(
            order: [.folder("Prod"), .connection("alpha"), .folder("Empty"), .folder("stage")],
            folders: [
                ConnectionFolder(name: "stage", connections: ["charlie"]),
                ConnectionFolder(name: "Prod", connections: ["secret-b", "bravo"]),
                ConnectionFolder(name: "Empty"),
            ]
        )
        let rows = ConnectionsPage.listRows(of: entries, layout: layout)
        #expect(
            names(rows) == [
                "alpha", "▾ Prod 2", "  secret-b in Prod", "  bravo in Prod", "▾ Empty 0", "▾ stage 1",
                "  charlie in stage",
            ]
        )

        let collapsed = ConnectionsPage.listRows(of: entries, layout: layout, collapsed: ["Prod"], isNamingNew: true)
        #expect(
            names(collapsed) == ["alpha", "▸ Prod 2", "▾ Empty 0", "▾ stage 1", "  charlie in stage", "new folder"]
        )
    }

    @Test("A row's menu moves it: the folders with its own ticked, New folder…, and Remove from folder when in one")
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
                "Rename", "Test connection", "Move to", "Prod", "stage", "New folder…", "Remove from folder", "Delete",
            ]
        )
        #expect(items.filter(\.isCurrent).map(\.label) == ["Prod"])
        #expect(items.first { $0.label == "Move to" }?.isHeader == true)

        let outside = SettingsConnectionsPage.menuItems(of: entry("alpha"), isUsed: false, folders: folders)
        #expect(!outside.contains { $0.label == "Remove from folder" })
        #expect(outside.filter(\.isCurrent).isEmpty)
    }

    @Test("A folder's menu: Rename, Add connection…, Bound to…, Delete")
    func folderMenuItems() {
        let items = SettingsConnectionsPage.folderMenuItems
        #expect(items.map(\.label) == ["Rename", "Add connection…", "Bound to…", "Delete"])
        #expect(items.filter(\.startsSection).map(\.label) == ["Delete"])
        #expect(Set(items.map(\.id)).count == items.count)
    }

    @Test("BOUND TO of a connection in a folder: the folder's projects ticked, grey and from folder; its own ticked")
    func boundChoices() {
        let projects = [
            ConnectionFolderProject(path: "/p/primrose", name: "Primrose"),
            ConnectionFolderProject(path: "/p/shop", name: "Shop"),
            ConnectionFolderProject(path: "/p/drakkar", name: "Drakkar"),
        ]
        let (choices, all) = SettingsConnectionsPage.boundChoices(
            projects: projects,
            binding: ConnectionBinding(projects: ["/p/shop"]),
            folder: ConnectionBinding(projects: ["/p/primrose/"])
        )
        #expect(all?.name == "All projects" && all?.isTicked == false && all?.isEnabled == true)
        #expect(choices.map(\.name) == ["Primrose", "Shop", "Drakkar"])
        #expect(choices.map(\.id) == ["/p/primrose", "/p/shop", "/p/drakkar"])
        let primrose = choices.first { $0.name == "Primrose" }
        #expect(primrose?.isTicked == true && primrose?.isEnabled == false && primrose?.note == "from folder")
        #expect(primrose?.hint == "From folder: move it out to drop Primrose")
        #expect(choices.first { $0.name == "Shop" }?.hint == nil)
        #expect(choices.filter(\.isTicked).map(\.name) == ["Primrose", "Shop"])
    }

    @Test("BOUND TO with All projects ticked: every project ticked and grey; from the folder, All projects grey too")
    func boundChoicesOfAllProjects() {
        let projects = [ConnectionFolderProject(path: "/p/shop", name: "Shop")]
        let every = ConnectionBinding(allProjects: true)
        let own = SettingsConnectionsPage.boundChoices(projects: projects, binding: every, folder: nil)
        #expect(own.pinned?.isTicked == true && own.pinned?.isEnabled == true)
        #expect(own.projects.allSatisfy { $0.isTicked && !$0.isEnabled })
        let given = SettingsConnectionsPage.boundChoices(projects: projects, binding: .none, folder: every)
        #expect(given.pinned?.isTicked == true && given.pinned?.isEnabled == false)
        #expect(given.pinned?.note == "from folder")
    }

    @Test("BOUND TO lists the open projects in tab order, then every other known one and the bound closed ones A–Z")
    func bindingProjectsOrder() {
        let open = [
            ConnectionFolderProject(path: "/p/drakkar", name: "drakkar"),
            ConnectionFolderProject(path: "/p/primrose", name: "Primrose"),
        ]
        // As the Welcome list has them: grouped ones among them, the open ones too.
        let known = [
            ConnectionFolderProject(path: "/p/shop", name: "Shop"),
            ConnectionFolderProject(path: "/w/billing", name: "billing-service"),
            ConnectionFolderProject(path: "/p/primrose", name: "Primrose"),
            ConnectionFolderProject(path: "/p/app10", name: "app10"),
            ConnectionFolderProject(path: "/p/app9", name: "app9"),
        ]
        let projects = SettingsModel.bindingProjects(
            open: open,
            known: known,
            bound: ["/gone/atlas/", "/p/shop"],
            name: { URL(filePath: $0).lastPathComponent }
        )
        #expect(
            projects.map(\.name) == ["drakkar", "Primrose", "app9", "app10", "atlas", "billing-service", "Shop"]
        )
        #expect(projects.first { $0.name == "atlas" }?.path == "/gone/atlas")
    }
}

@MainActor
@Suite("Dragging in the list of Settings › Connections")
struct ConnectionsDropTests {
    /// The list of the drawn example, rows 38 and headers 28 tall, 1 apart, from y 0 of a list at x 0.
    ///
    /// tracker, ZABBIX_TOKEN, ▾ PRIMROSE (prod, landing), ▾ STAGING (stage).
    private static let rows: [ConnectionDragRow] = {
        let kinds: [ConnectionDragRow.Kind] = [
            .connection("tracker", folder: nil), .connection("ZABBIX_TOKEN", folder: nil),
            .folder("Primrose", isExpanded: true), .connection("prod", folder: "Primrose"),
            .connection("landing", folder: "Primrose"), .folder("Staging", isExpanded: true),
            .connection("stage", folder: "Staging"),
        ]
        var y: CGFloat = 0
        return kinds.map { kind in
            let height: CGFloat = if case .folder = kind { 28 } else { 38 }
            defer { y += height + 1 }
            return ConnectionDragRow(kind: kind, frame: CGRect(x: 8, y: y, width: 284, height: height))
        }
    }()
    private static let list = CGRect(x: 0, y: 0, width: 300, height: 400)
    private static let nameX: CGFloat = 8 + 26

    private func target(_ item: ConnectionListItem, x: CGFloat = 100, y: CGFloat) -> ConnectionDropTarget? {
        ConnectionsDrop.target(
            at: CGPoint(x: x, y: y),
            dragging: item,
            rows: Self.rows,
            list: Self.list,
            nameX: Self.nameX
        )
    }

    private func place(_ target: ConnectionDropTarget?) -> ConnectionListPlace? {
        target?.place
    }

    @Test("A row drops among rows outside folders, in a folder's gap, on a header's middle; not in its own gaps")
    func rowTargets() {
        let landing = ConnectionListItem.connection("landing")
        // Between tracker (0…38) and ZABBIX_TOKEN (39…77).
        #expect(place(target(landing, y: 40)) == ConnectionListPlace(before: .connection("ZABBIX_TOKEN")))
        // Under the last row outside folders, above the PRIMROSE header (78…106): out of its folder, to the top.
        #expect(place(target(landing, y: 79)) == ConnectionListPlace(before: .folder("Primrose")))
        // The middle of the STAGING header (185…213); between folders a row has no gap of the top level.
        #expect(target(landing, y: 199) == .folder("Staging"))
        #expect(target(landing, y: 186) == nil)
        // Between prod and landing, and under landing, are landing's own gaps: a drop there changes nothing.
        #expect(target(landing, y: 146) == nil)
        // Its own folder's header is no target.
        #expect(target(landing, y: 92) != .folder("Primrose"))
        // Empty space under the folders puts a row nowhere: the top level's end is above them.
        #expect(target(landing, y: 300) == nil)
        #expect(target(landing, x: 320, y: 40) == nil)
        let gaps = ConnectionsDrop.gaps(of: Self.rows, dragging: landing).filter { $0.level == 0 }
        #expect(gaps.allSatisfy { $0.place.before != .folder("Staging") && !$0.isEnd })
    }

    @Test("Rows on one line and on two mixed: each gap lies midway between the rows it parts, wherever they end")
    func mixedHeights() {
        // radar-reports on two lines (0…38), ZABBIX_TOKEN on one (39…67), ▾ PRIMROSE (68…96), landing on one
        // (97…125), app on two (126…164).
        let sized: [(ConnectionDragRow.Kind, CGFloat)] = [
            (.connection("radar-reports", folder: nil), 38), (.connection("ZABBIX_TOKEN", folder: nil), 28),
            (.folder("Primrose", isExpanded: true), 28), (.connection("landing", folder: "Primrose"), 28),
            (.connection("app", folder: "Primrose"), 38),
        ]
        var y: CGFloat = 0
        let rows = sized.map { kind, height in
            defer { y += height + 1 }
            return ConnectionDragRow(kind: kind, frame: CGRect(x: 8, y: y, width: 284, height: height))
        }
        func target(_ item: ConnectionListItem, at y: CGFloat) -> ConnectionDropTarget? {
            ConnectionsDrop.target(
                at: CGPoint(x: 100, y: y),
                dragging: item,
                rows: rows,
                list: Self.list,
                nameX: Self.nameX
            )
        }
        let app = ConnectionListItem.connection("app")
        #expect(
            target(.connection("landing"), at: 36)?.place
                == ConnectionListPlace(before: .connection("ZABBIX_TOKEN"))
        )
        #expect(target(.connection("landing"), at: 66)?.place == ConnectionListPlace(before: .folder("Primrose")))
        #expect(target(.connection("ZABBIX_TOKEN"), at: 82) == .folder("Primrose"))
        let gaps = ConnectionsDrop.gaps(of: rows, dragging: .connection("radar-reports"))
        let beforeApp = gaps.first { $0.place == ConnectionListPlace(folder: "Primrose", before: app) }
        #expect(beforeApp?.y == 125.5)
        #expect(gaps.contains { $0.place == ConnectionListPlace(folder: "Primrose") && $0.y == 164.5 })
    }

    @Test("Under a folder's last row a row goes to that folder's end, on either side of the header's name")
    func underFolder() {
        let token = ConnectionListItem.connection("ZABBIX_TOKEN")
        let under = CGFloat(185)
        #expect(place(target(token, x: Self.nameX - 4, y: under)) == ConnectionListPlace(folder: "Primrose"))
        #expect(place(target(token, x: Self.nameX + 4, y: under)) == ConnectionListPlace(folder: "Primrose"))
    }

    @Test("A folder drops only between folders or at the end, never among rows, beside itself or into a folder")
    func folderTargets() {
        let staging = ConnectionListItem.folder("Staging")
        #expect(place(target(staging, y: 75)) == ConnectionListPlace(before: .folder("Primrose")))
        #expect(target(staging, y: 40) == nil)
        #expect(target(staging, y: 92) != .folder("Primrose"))
        let gaps = ConnectionsDrop.gaps(of: Self.rows, dragging: staging)
        #expect(gaps.allSatisfy { $0.place.folder == nil && $0.level == 0 })
        #expect(gaps.allSatisfy { $0.place.before?.isConnection != true })
        #expect(!gaps.contains { $0.place.before == staging || $0.isEnd })
        let primrose = ConnectionsDrop.gaps(of: Self.rows, dragging: .folder("Primrose"))
        #expect(primrose.contains { $0.isEnd })
    }

    @Test("The copy says what a drop does")
    func hints() {
        let gapOut = ConnectionDropTarget.gap(ConnectionDropGap(place: ConnectionListPlace(), y: 0, level: 0, index: 0))
        let gapIn = ConnectionDropTarget.gap(
            ConnectionDropGap(place: ConnectionListPlace(folder: "Primrose"), y: 0, level: 1, index: 0)
        )
        let row = ConnectionListItem.connection("landing")
        #expect(ConnectionsDrop.hint(for: row, from: "Primrose", target: gapOut) == "Remove from Primrose")
        #expect(ConnectionsDrop.hint(for: row, from: "Primrose", target: gapIn) == "Move here")
        #expect(ConnectionsDrop.hint(for: row, from: nil, target: .folder("Primrose")) == "Move to Primrose")
        #expect(ConnectionsDrop.hint(for: row, from: nil, target: gapOut) == "Move here")
        #expect(ConnectionsDrop.hint(for: row, from: nil, target: nil) == "Drop between rows or on a folder")
        #expect(ConnectionsDrop.hint(for: .folder("F"), from: nil, target: nil) == "Drop between rows or folders")
        #expect(ConnectionsDrop.hint(for: .folder("F"), from: nil, target: gapOut) == "Move here")
    }
}
