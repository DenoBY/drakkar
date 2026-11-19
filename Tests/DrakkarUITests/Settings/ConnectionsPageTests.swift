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

        #expect(ConnectionsPage.waiting(of: entry(ssh), needsSignIn: true) == nil)
        #expect(ConnectionsPage.waiting(of: entry(Self.open), needsSignIn: false) == nil)
        #expect(ConnectionsPage.waiting(of: entry(Self.open), needsSignIn: true) == "needs sign-in")
        let waiting = entry(Self.keyed, allowed: Self.open)
        #expect(ConnectionsPage.waiting(of: waiting, needsSignIn: true) == "waits for Allow")
    }

    @Test("A row outside folders names its own binding, or not bound")
    func topLevelBinding() {
        #expect(ConnectionsPage.bindingWords(own: ["xyz-shop", "xyz-bot"], folder: nil) == "xyz-shop, xyz-bot")
        #expect(ConnectionsPage.bindingWords(own: ["radar-reports"], folder: nil) == "radar-reports")
        #expect(ConnectionsPage.bindingWords(own: [], folder: nil) == "not bound")
    }

    @Test("A row in a bound folder names only what it adds, as also …; nothing when its folder says it all")
    func boundFolderBinding() {
        #expect(ConnectionsPage.bindingWords(own: [], folder: ["Primrose"]) == "")
        #expect(ConnectionsPage.bindingWords(own: ["Primrose"], folder: ["Primrose"]) == "")
        let added = ConnectionsPage.bindingWords(own: ["Primrose", "radar-reports"], folder: ["Primrose"])
        #expect(added == "also radar-reports")
        #expect(ConnectionsPage.bindingWords(own: ["Scratch"], folder: ["Primrose"]) == "also Scratch")
    }

    @Test("A row in a folder bound to no one names its projects plainly, with no also")
    func unboundFolderBinding() {
        #expect(ConnectionsPage.bindingWords(own: ["xyz-shop", "xyz-bot"], folder: []) == "xyz-shop, xyz-bot")
        #expect(ConnectionsPage.bindingWords(own: ["xyz-bot"], folder: []) == "xyz-bot")
        #expect(ConnectionsPage.bindingWords(own: [], folder: []) == "")
    }

    @Test("A row names its environment only where it differs from most of its group, outside folders or in a folder")
    func shownEnvironments() {
        let layout = ConnectionLayout(
            order: [.connection("tok"), .connection("rad"), .connection("tracker"), .folder("XYZ"), .folder("TIE")],
            folders: [
                ConnectionFolder(name: "XYZ", connections: ["XYZ.server1", "XYZ.server2", "XYZ.mysql"]),
                ConnectionFolder(name: "TIE", connections: ["TIE.a", "TIE.b"]),
            ]
        )
        var environments: [String: ServerEnvironment] = [
            "rad": .production, "XYZ.server1": .production, "XYZ.server2": .production, "XYZ.mysql": .production,
            "TIE.a": .staging, "TIE.b": .production,
        ]
        // All production: no row says it; a secret or a server with none counts in no way.
        let allProduction = ConnectionsPage.shownEnvironments(layout: layout) { environments[$0] }
        #expect(allProduction.keys.allSatisfy { $0.hasPrefix("TIE.") })
        // One staging among production stands out alone.
        environments["XYZ.server2"] = .staging
        let shown = ConnectionsPage.shownEnvironments(layout: layout) { environments[$0] }
        #expect(shown["XYZ.server2"] == .staging)
        #expect(shown["XYZ.server1"] == nil && shown["XYZ.mysql"] == nil && shown["rad"] == nil)
        // As many of one as of another: no usual one, so each names its own.
        #expect(shown["TIE.a"] == .staging && shown["TIE.b"] == .production)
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
        #expect(ConnectionForm.read("  ", naming: ConnectionNaming()) == .empty)
        guard case .problem(let bad) = ConnectionForm.read("{", naming: ConnectionNaming()) else {
            Issue.record("no reason")
            return
        }
        #expect(bad.message.hasPrefix("Not valid JSON"))
        let text = #"{"mcpServers": {"chats": {"url": "https://c/mcp", "headers": {"A": "${K}"}}}}"#
        guard case .servers(let servers, let secrets) = ConnectionForm.read(text, naming: ConnectionNaming()) else {
            Issue.record("no servers")
            return
        }
        #expect(servers.map(\.name) == ["chats"])
        #expect(secrets == ["K"])
        guard case .problem(let taken) = ConnectionForm.read(text, naming: Self.naming(["chats"])) else {
            Issue.record("the taken name passed")
            return
        }
        #expect(taken.message == "Couldn’t add: there is already a connection named chats")
    }

    @Test("A plain secret's name must be an env name")
    func secretName() {
        #expect(ConnectionForm.secretNameProblem("TOKEN", naming: ConnectionNaming()) == nil)
        #expect(
            ConnectionForm.secretNameProblem("two words", naming: ConnectionNaming())?.fix
                == "Use letters, digits and _."
        )
        #expect(ConnectionForm.secretNameProblem("TOKEN", naming: Self.naming(["TOKEN"])) != nil)
    }

    @Test("A new connection outside folders takes no folder's name, nor Drakkar's, nor one agents or scripts mix up")
    func newNameInScope() {
        let naming = ConnectionNaming(
            connections: [
                Connection(name: "primrose.landing", kind: .ssh(SSHServer(host: "h", user: "u", key: .stored))),
                Connection(name: "primrose.API_KEY", kind: .secret),
            ],
            folders: ["primrose"]
        )
        #expect(ConnectionForm.serverNameProblem("landing", naming: naming) == nil)
        #expect(
            ConnectionForm.serverNameProblem("primrose", naming: naming)?.message
                == "Couldn’t add: there is already a folder named primrose"
        )
        #expect(
            ConnectionForm.serverNameProblem("drakkar", naming: naming)?.message
                == "Couldn’t add: drakkar is Drakkar’s own name"
        )
        #expect(
            naming.problem("primrose_landing", kind: .mcpHTTP(MCPHTTPServer(url: "https://x")))
                == .sameForAgents(other: "primrose.landing", as: "primrose_landing")
        )
        #expect(
            // A secret of one name in a folder and outside it may be: an agent that gets both gets neither.
            ConnectionForm.secretNameProblem("API_KEY", naming: naming) == nil
        )
        #expect(ConnectionForm.secretNameProblem("API_KEY", naming: naming) == nil)
    }

    private static func naming(_ names: [String]) -> ConnectionNaming {
        ConnectionNaming(connections: names.map { Connection(name: $0, kind: .secret) })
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

    @Test("A folder's name another folder has in any case is refused, its own name in another case is not")
    func nameProblem() {
        let snapshot = ConnectionsSnapshot(
            entries: [
                ConnectionEntry(name: "tracker", current: Connection(name: "tracker", kind: .secret), allowed: nil)
            ],
            folders: [ConnectionFolder(name: "prod"), ConnectionFolder(name: "stage")]
        )
        #expect(
            ConnectionsPage.folderNameProblem("prod", renaming: nil, snapshot: snapshot)
                == "there is already a folder prod"
        )
        #expect(ConnectionsPage.folderNameProblem("stage", renaming: "prod", snapshot: snapshot) != nil)
        #expect(ConnectionsPage.folderNameProblem("PROD", renaming: "prod", snapshot: snapshot) == nil)
        #expect(ConnectionsPage.folderNameProblem("dev", renaming: nil, snapshot: snapshot) == nil)
        #expect(
            ConnectionsPage.folderNameProblem("tracker", renaming: nil, snapshot: snapshot)
                == "there is already a connection tracker"
        )
        #expect(
            ConnectionsPage.folderNameProblem("drakkar", renaming: nil, snapshot: snapshot)
                == "drakkar is Drakkar’s own name"
        )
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

    @Test("A folder's menu: Rename, Add connection…, Bound to…, Delete")
    func folderMenuItems() {
        let items = SettingsConnectionsPage.folderMenuItems
        #expect(items.map(\.label) == ["Rename", "Add connection…", "Bound to…", "Delete"])
        #expect(items.filter(\.startsSection).map(\.label) == ["Delete"])
        #expect(Set(items.map(\.id)).count == items.count)
    }

    @Test("A new connection's name in a folder is checked against that folder's names only")
    func namingInFolder() {
        let secret = Connection(name: "prod.TOKEN", kind: .secret)
        let inProd = ConnectionNaming(connections: [secret], folders: ["prod"], folder: "prod")
        #expect(inProd.problem("TOKEN", kind: .secret) != nil)
        #expect(inProd.problem("OTHER", kind: .secret) == nil)
        let outside = ConnectionNaming(connections: [secret], folders: ["prod"])
        #expect(outside.problem("TOKEN", kind: .secret) == nil)
    }

    @Test("BOUND TO of a connection in a folder: the folder's projects ticked, grey and from folder; its own ticked")
    func boundChoices() {
        let projects = [
            ConnectionFolderProject(path: "/p/primrose", name: "Primrose"),
            ConnectionFolderProject(path: "/p/shop", name: "Shop"),
            ConnectionFolderProject(path: "/p/drakkar", name: "Drakkar"),
        ]
        let choices = SettingsConnectionsPage.boundChoices(
            projects: projects,
            binding: ConnectionBinding(projects: ["/p/shop"]),
            folder: ConnectionBinding(projects: ["/p/primrose/"])
        )
        #expect(choices.projects.map(\.name) == ["Primrose", "Shop", "Drakkar"])
        #expect(choices.pinned.name == "Scratch" && !choices.pinned.isTicked)
        let primrose = choices.projects.first { $0.name == "Primrose" }
        #expect(primrose?.isTicked == true && primrose?.isEnabled == false && primrose?.note == "from folder")
        #expect(choices.projects.filter(\.isTicked).map(\.name) == ["Primrose", "Shop"])
        #expect(SettingsConnectionsPage.boundAgent(ofChoice: choices.projects[1].id) == .project("/p/shop"))
        #expect(SettingsConnectionsPage.boundAgent(ofChoice: choices.pinned.id) == .scratch)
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
