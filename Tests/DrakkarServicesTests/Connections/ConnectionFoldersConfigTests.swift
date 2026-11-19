import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("The folders of connections.json")
struct ConnectionFoldersConfigTests {
    private let temp: TempFolder
    private let keychain: FakeKeychain
    private let config: ConnectionsConfig

    init() throws {
        temp = try TempFolder()
        keychain = FakeKeychain()
        config = ConnectionsConfig(folder: AppSupportFolder(url: temp.url), keychain: keychain)
    }

    private var liveFile: URL { temp.url.appending(path: ConnectionsConfig.fileName) }
    private var allowedFile: URL { temp.url.appending(path: ConnectionsConfig.allowedFileName) }

    private func http(_ name: String, _ url: String = "https://x.example/mcp") -> Connection {
        Connection(name: name, kind: .mcpHTTP(MCPHTTPServer(url: url)))
    }

    private func ssh(_ name: String) -> Connection {
        Connection(name: name, kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))
    }

    private func text(_ file: URL) throws -> String {
        try String(contentsOf: file, encoding: .utf8)
    }

    @Test("A file of an earlier Drakkar, with no folders, reads as it did and is written without them")
    func earlierFormat() async throws {
        let old =
            #"{"version":1,"connections":[{"name":"logs","kind":"mcp","server":{"url":"https://x.example/mcp"}}]}"#
        try old.write(to: liveFile, atomically: true, encoding: .utf8)

        let snapshot = await config.snapshot()
        #expect(snapshot.fileProblem == nil)
        #expect(snapshot.entries.map(\.name) == ["logs"])
        #expect(snapshot.folders.isEmpty)
        #expect(try await config.moveFoldersIntoNames() == nil)

        _ = try await config.saveFromForm(http("chats"), replacing: nil)
        #expect(!(try text(liveFile)).contains("folders"))
    }

    @Test("Folders are made kebab-case, renamed and deleted, empty ones kept; a blank or taken name is refused")
    func addRenameDelete() async throws {
        _ = try await config.saveFromForm(http("logs"), replacing: nil)
        try await config.addFolder("  My servers  ")
        try await config.addFolder("Empty")
        #expect(
            await config.snapshot().folders == [ConnectionFolder(name: "my-servers"), ConnectionFolder(name: "empty")]
        )

        await #expect(throws: ConnectionsConfigError.invalidFolderName) { try await config.addFolder("   ") }
        await #expect(throws: ConnectionsConfigError.folderProblem(.folderExists("empty"))) {
            try await config.addFolder("EMPTY")
        }
        await #expect(throws: ConnectionsConfigError.folderProblem(.folderExists("empty"))) {
            try await config.renameFolder("my-servers", to: "empty")
        }
        await #expect(throws: ConnectionsConfigError.folderProblem(.connectionExists("logs"))) {
            try await config.addFolder("logs")
        }
        await #expect(throws: ConnectionsConfigError.folderProblem(.reserved("drakkar"))) {
            try await config.addFolder("Drakkar")
        }

        try await config.file("logs", in: "my-servers")
        try await config.renameFolder("my-servers", to: "Prod")
        #expect(await config.snapshot().folder(of: "prod.logs") == "prod")

        try await config.removeFolder("prod")
        let after = await config.snapshot()
        #expect(after.folders == [ConnectionFolder(name: "empty")])
        #expect(after.entry(named: "logs") != nil)
        await #expect(throws: ConnectionsConfigError.noSuchFolder("prod")) { try await config.removeFolder("prod") }
    }

    @Test("A connection moved into a folder takes it into its name, with its values and its Allow; out, it drops it")
    func move() async throws {
        _ = try await config.saveFromForm(ssh("logs"), replacing: nil)
        try await keychain.store("key", for: "logs/\(ConnectionSecrets.sshKeyName)")
        let moved = try await config.addFolder("prod", moving: "logs")
        #expect(moved == [ConnectionRename(from: "logs", to: "prod.logs")])
        let filed = await config.snapshot()
        #expect(filed.folder(of: "prod.logs") == "prod")
        #expect(filed.entry(named: "prod.logs")?.change == nil)
        #expect(keychain.items == ["prod.logs/\(ConnectionSecrets.sshKeyName)": "key"])

        try await config.addFolder("stage")
        #expect(
            try await config.file("prod.logs", in: "stage") == [ConnectionRename(from: "prod.logs", to: "stage.logs")]
        )
        #expect(await config.snapshot().folders.first { $0.name == "prod" }?.connections == [])

        try await config.file("stage.logs", in: nil)
        #expect(await config.snapshot().folder(of: "logs") == nil)
        #expect(await config.snapshot().order == [.connection("logs"), .folder("prod"), .folder("stage")])

        await #expect(throws: ConnectionsConfigError.noSuchFolder("gone")) { try await config.file("logs", in: "gone") }
        await #expect(throws: ConnectionsConfigError.noSuchConnection("nope")) {
            try await config.file("nope", in: "prod")
        }
        await #expect(throws: ConnectionsConfigError.noSuchConnection("nope")) {
            try await config.addFolder("new", moving: "nope")
        }
    }

    @Test(
        "A name is unique within its folder: one in another folder or outside folders is not taken, a move is refused"
    )
    func scopedNames() async throws {
        _ = try await config.saveFromForm(ssh("prod"), replacing: nil)
        try await config.addFolder("primrose")
        _ = try await config.saveFromForm(ssh("primrose.prod"), replacing: nil)
        _ = try await config.saveFromForm(ssh("drakkar-site.prod"), replacing: nil)
        let names = Set(await config.snapshot().entries.map(\.name))
        #expect(names == ["prod", "primrose.prod", "drakkar-site.prod"])

        await #expect(throws: ConnectionsConfigError.moveProblem(.folderHas(folder: "primrose", name: "prod"))) {
            try await config.file("prod", in: "primrose")
        }
        await #expect(throws: ConnectionsConfigError.moveProblem(.connectionExists("prod"))) {
            try await config.file("primrose.prod", in: nil)
        }
        await #expect(throws: ConnectionsConfigError.nameProblem(.folderExists("primrose"))) {
            try await config.rename("prod", to: "primrose")
        }
        await #expect(throws: ConnectionsConfigError.nameProblem(.reserved("drakkar"))) {
            _ = try await config.saveFromForm(ssh("drakkar"), replacing: nil)
        }
        await #expect(
            throws: ConnectionsConfigError.nameProblem(.sameForAgents(other: "primrose.prod", as: "primrose_prod"))
        ) {
            try await config.propose(ssh("primrose_prod"))
        }
        await #expect(throws: ConnectionsConfigError.folderRemoval(connection: "prod", .connectionExists("prod"))) {
            try await config.removeFolder("primrose")
        }
        #expect(
            ConnectionsConfigError.folderRemoval(connection: "prod", .connectionExists("prod")).description
                == "Its prod would move up next to prod. Rename one of them first."
        )
    }

    @Test("A plain secret in a folder goes in its own name, and another folder may have one of that name")
    func secretEnvNames() async throws {
        try await config.addFolder("drakkar-site")
        _ = try await config.saveFromForm(Connection(name: "drakkar-site.API_KEY", kind: .secret), replacing: nil)
        let secret = try #require(await config.snapshot().entry(named: "drakkar-site.API_KEY")?.current)
        #expect(secret.secretNames == ["API_KEY"])
        #expect(ConnectionEnv.variable(of: secret.name) == "API_KEY")
        _ = try await config.saveFromForm(Connection(name: "API_KEY", kind: .secret), replacing: nil)
        try await config.remove("API_KEY")

        try await keychain.store("v", for: "drakkar-site.API_KEY/API_KEY")
        try await config.renameFolder("drakkar-site", to: "acme")
        #expect(keychain.items == ["acme.API_KEY/API_KEY": "v"])
        try await config.removeFolder("acme")
        #expect(keychain.items == ["API_KEY/API_KEY": "v"])
    }

    @Test("A connection keeps its folder through a save, an agent's change, Allow and a rename; a delete forgets it")
    func keptThroughChanges() async throws {
        try await config.addFolder("prod")
        let logs = http("prod.logs")
        _ = try await config.saveFromForm(logs, replacing: nil)

        _ = try await config.saveFromForm(http("prod.logs", "https://y.example/mcp"), replacing: logs)
        try await config.propose(http("prod.logs", "https://z.example/mcp"))
        try await config.allow("prod.logs", shown: http("prod.logs", "https://z.example/mcp"))
        #expect(await config.snapshot().folder(of: "prod.logs") == "prod")
        #expect(!(try text(allowedFile)).contains("folders"))

        try await config.rename("prod.logs", to: "prod.edge-logs")
        #expect(await config.snapshot().folders == [ConnectionFolder(name: "prod", connections: ["prod.edge-logs"])])

        let entry = try #require(await config.snapshot().entry(named: "prod.edge-logs"))
        try await config.remove("prod.edge-logs")
        #expect(await config.snapshot().folders == [ConnectionFolder(name: "prod")])
        try await config.restore(entry, at: ConnectionListPlace(folder: "prod"))
        #expect(await config.snapshot().folder(of: "prod.edge-logs") == "prod")
    }

    @Test("A rename to a name in another folder moves the connection there, making the folder when there is none")
    func renameAcrossFolders() async throws {
        _ = try await config.saveFromForm(http("logs"), replacing: nil)
        try await config.rename("logs", to: "acme.logs")
        let snapshot = await config.snapshot()
        #expect(snapshot.folders == [ConnectionFolder(name: "acme", connections: ["acme.logs"])])
        #expect(snapshot.order == [.folder("acme")])
    }

    @Test("Folders persist in connections.json and a fresh read finds them")
    func persisted() async throws {
        _ = try await config.saveFromForm(http("logs"), replacing: nil)
        try await config.addFolder("Prod", moving: "logs")
        try await config.addFolder("Empty")

        let again = ConnectionsConfig(folder: AppSupportFolder(url: temp.url), keychain: FakeKeychain())
        let snapshot = await again.snapshot()
        #expect(snapshot.folders.map(\.name) == ["prod", "empty"])
        #expect(snapshot.folder(of: "prod.logs") == "prod")
        #expect(try text(liveFile).contains(#""version" : 2"#))
    }

    @Test("A broken or doubled folders block made by hand costs no connection; a name's folder files it")
    func handEdited() async throws {
        let server = #"{"name":"a.logs","kind":"mcp","server":{"url":"https://x.example/mcp"}}"#
        try #"{"version":2,"connections":[\#(server)],"folders":"oops"}"#
            .write(to: liveFile, atomically: true, encoding: .utf8)
        var snapshot = await config.snapshot()
        #expect(snapshot.fileProblem == nil && snapshot.entries.count == 1)
        #expect(snapshot.folders == [ConnectionFolder(name: "a", connections: ["a.logs"])])

        let folders =
            #"[{"name":"a","connections":["a.logs"]},{"name":"A","connections":[]},"#
            + #"{"name":" ","connections":[]},{"name":"b","connections":["a.logs"]}]"#
        try #"{"version":2,"connections":[\#(server)],"folders":\#(folders)}"#
            .write(to: liveFile, atomically: true, encoding: .utf8)
        snapshot = await config.snapshot()
        #expect(
            snapshot.folders == [ConnectionFolder(name: "a", connections: ["a.logs"]), ConnectionFolder(name: "b")]
        )
    }

    // MARK: - Folders into names

    @Test("A file of a Drakkar before folders were in names moves them in once: kebab-case folders, values follow")
    func movesFoldersIntoNames() async throws {
        let server = { (name: String) in #"{"name":"\#(name)","kind":"mcp","server":{"url":"https://x.example/mcp"}}"# }
        let connections =
            [server("logs"), server("prod"), #"{"name":"API_KEY","kind":"secret"}"#, server("edge")]
            .joined(separator: ",")
        let folders =
            #"[{"name":"My servers","connections":["logs","API_KEY"]},{"name":"prod","connections":["edge"]},"#
            + #"{"name":"Drakkar","connections":[]}]"#
        let order = #"[{"folder":"My servers"},{"connection":"prod"},{"folder":"prod"},{"folder":"Drakkar"}]"#
        try #"{"version":1,"connections":[\#(connections)],"folders":\#(folders),"order":\#(order)}"#
            .write(to: liveFile, atomically: true, encoding: .utf8)
        try #"{"version":1,"connections":[\#(server("logs"))]}"#.write(
            to: allowedFile,
            atomically: true,
            encoding: .utf8
        )
        try await keychain.store("v", for: "API_KEY/API_KEY")
        try await keychain.store("t", for: "logs/TOKEN")

        let migration = try #require(try await config.moveFoldersIntoNames())
        #expect(
            migration.folders == [
                ConnectionRename(from: "My servers", to: "my-servers"),
                // A connection outside folders and Drakkar's own server keep their names.
                ConnectionRename(from: "prod", to: "prod-2"),
                ConnectionRename(from: "Drakkar", to: "drakkar-2"),
            ]
        )
        #expect(
            migration.connections == [
                ConnectionRename(from: "logs", to: "my-servers.logs"),
                ConnectionRename(from: "API_KEY", to: "my-servers.API_KEY"),
                ConnectionRename(from: "edge", to: "prod-2.edge"),
            ]
        )
        let snapshot = await config.snapshot()
        #expect(
            snapshot.order == [.connection("prod"), .folder("my-servers"), .folder("prod-2"), .folder("drakkar-2")]
        )
        #expect(snapshot.folder(of: "my-servers.logs") == "my-servers")
        #expect(snapshot.entry(named: "my-servers.logs")?.allowed != nil)
        #expect(keychain.items == ["my-servers.API_KEY/API_KEY": "v", "my-servers.logs/TOKEN": "t"])
        #expect(try await config.moveFoldersIntoNames() == nil)
    }

    @Test(
        "A move of folders into names that fails halfway costs no value: the file stays as it was, and a retry ends it"
    )
    func failedMoveIntoNames() async throws {
        let server = { (name: String) in #"{"name":"\#(name)","kind":"mcp","server":{"url":"https://x.example/mcp"}}"# }
        let folders = #"[{"name":"Primrose","connections":["landing","logs"]}]"#
        let old = #"{"version":1,"connections":[\#(server("landing")),\#(server("logs"))],"folders":\#(folders)}"#
        try old.write(to: liveFile, atomically: true, encoding: .utf8)
        try await keychain.store("a", for: "landing/TOKEN")
        try await keychain.store("b", for: "logs/TOKEN")
        keychain.failReads(of: "logs/TOKEN")

        await #expect(throws: ConnectionsConfigError.self) { _ = try await config.moveFoldersIntoNames() }
        #expect(try text(liveFile) == old)
        // Values on their way are nobody's left values, and the list keeps its folder by the old names.
        #expect(try await config.removeLeftValues() == 0)
        #expect(keychain.items.count == 2)
        #expect(
            await config.snapshot().folders == [ConnectionFolder(name: "Primrose", connections: ["landing", "logs"])]
        )
        _ = try await config.saveFromForm(http("chats"), replacing: nil)
        #expect(try text(liveFile).contains(#""version" : 1"#) && (try text(liveFile)).contains("Primrose"))
        await #expect(throws: ConnectionsConfigError.foldersNotInNames) { try await config.addFolder("stage") }

        keychain.failReads(of: nil)
        await config.recoverMoves()
        #expect(keychain.items == ["landing/TOKEN": "a", "logs/TOKEN": "b"])
        let migration = try #require(try await config.moveFoldersIntoNames())
        #expect(migration.connections.map(\.to) == ["primrose.landing", "primrose.logs"])
        #expect(keychain.items == ["primrose.landing/TOKEN": "a", "primrose.logs/TOKEN": "b"])
        #expect(await config.snapshot().entry(named: "chats") != nil)
        #expect(try await config.removeLeftValues() == 0)
    }

    @Test("A folder's rename that fails halfway puts the values that moved back, so a start keeps them")
    func failedRelocate() async throws {
        try await config.addFolder("primrose")
        _ = try await config.saveFromForm(http("primrose.a"), replacing: nil)
        _ = try await config.saveFromForm(http("primrose.b"), replacing: nil)
        try await keychain.store("a", for: "primrose.a/TOKEN")
        try await keychain.store("b", for: "primrose.b/TOKEN")
        keychain.failReads(of: "primrose.b/TOKEN")

        await #expect(throws: ConnectionsConfigError.self) { try await config.renameFolder("primrose", to: "acme") }
        #expect(keychain.items == ["primrose.a/TOKEN": "a", "primrose.b/TOKEN": "b"])
        #expect(await config.snapshot().folders.map(\.name) == ["primrose"])
        #expect(try await config.removeLeftValues() == 0)
    }

    @Test("The same rename asked twice at once moves the values once and keeps them under the new name")
    func renameTwiceAtOnce() async throws {
        _ = try await config.saveFromForm(ssh("prod-logs"), replacing: nil)
        try await keychain.store("key", for: "prod-logs/\(ConnectionSecrets.sshKeyName)")
        async let first: Void = config.rename("prod-logs", to: "edge-logs")
        async let second: Void = config.rename("prod-logs", to: "edge-logs")
        _ = try? await (first, second)
        #expect(keychain.items == ["edge-logs/\(ConnectionSecrets.sshKeyName)": "key"])
        #expect(await config.snapshot().entry(named: "edge-logs") != nil)
    }

    @Test("Values that can't go back after a failed rename stay noted until a start can put them back")
    func failedMoveBack() async throws {
        try await config.addFolder("primrose")
        _ = try await config.saveFromForm(http("primrose.a"), replacing: nil)
        _ = try await config.saveFromForm(http("primrose.b"), replacing: nil)
        try await keychain.store("a", for: "primrose.a/TOKEN")
        try await keychain.store("b", for: "primrose.b/TOKEN")
        keychain.failReads(of: ["primrose.b/TOKEN", "acme.a/TOKEN"])

        await #expect(throws: ConnectionsConfigError.self) { try await config.renameFolder("primrose", to: "acme") }
        #expect(keychain.items["acme.a/TOKEN"] == "a")
        #expect(try await config.removeLeftValues() == 0)
        await config.recoverMoves()
        #expect(keychain.items["acme.a/TOKEN"] == "a")

        keychain.failReads(of: nil)
        await config.recoverMoves()
        #expect(keychain.items == ["primrose.a/TOKEN": "a", "primrose.b/TOKEN": "b"])
    }

    @Test("A value the user set under the old name since a failed rename wins over the one that moved")
    func recoveryKeepsNewerValue() async throws {
        _ = try await config.saveFromForm(http("logs"), replacing: nil)
        try await keychain.store("old", for: "prod.logs/TOKEN")
        try await keychain.store("new", for: "logs/TOKEN")
        let moving = temp.url.appending(path: "connections-moving.json")
        try #"[{"from":"logs","to":"prod.logs"}]"#.write(to: moving, atomically: true, encoding: .utf8)
        await config.recoverMoves()
        #expect(keychain.items == ["logs/TOKEN": "new"])
    }

    @Test("A move of folders into names cut short after the copy was written takes the file's connection in again")
    func moveIntoNamesCutAfterCopy() async throws {
        let server = { (name: String) in #"{"name":"\#(name)","kind":"mcp","server":{"url":"https://x.example/mcp"}}"# }
        let folders = #"[{"name":"Primrose","connections":["landing"]}]"#
        try #"{"version":1,"connections":[\#(server("landing"))],"folders":\#(folders)}"#
            .write(to: liveFile, atomically: true, encoding: .utf8)
        try #"{"version":2,"connections":[\#(server("primrose.landing"))]}"#
            .write(to: allowedFile, atomically: true, encoding: .utf8)
        try await keychain.store("v", for: "primrose.landing/TOKEN")
        let moving = temp.url.appending(path: "connections-moving.json")
        try #"[{"from":"landing","to":"primrose.landing"}]"#.write(to: moving, atomically: true, encoding: .utf8)

        await config.recoverMoves()
        #expect(keychain.items == ["primrose.landing/TOKEN": "v"])
        let migration = try #require(try await config.moveFoldersIntoNames())
        #expect(migration.connections == [ConnectionRename(from: "landing", to: "primrose.landing")])
        let snapshot = await config.snapshot()
        #expect(snapshot.entries.map(\.name) == ["primrose.landing"])
        #expect(snapshot.entry(named: "primrose.landing")?.change == nil)
        #expect(snapshot.folder(of: "primrose.landing") == "primrose")
        #expect(keychain.items == ["primrose.landing/TOKEN": "v"])
    }

    @Test("Values a crash left under new names the files don't hold go back to the names they do")
    func recoversMoves() async throws {
        _ = try await config.saveFromForm(http("logs"), replacing: nil)
        try await keychain.store("v", for: "prod.logs/TOKEN")
        let moving = temp.url.appending(path: "connections-moving.json")
        try #"[{"from":"logs","to":"prod.logs"}]"#.write(to: moving, atomically: true, encoding: .utf8)
        #expect(try await config.removeLeftValues() == 0)

        await config.recoverMoves()
        #expect(keychain.items == ["logs/TOKEN": "v"])
        #expect(!FileManager.default.fileExists(atPath: moving.path(percentEncoded: false)))
    }

    @Test("A file whose names a tool or an agent can't tell apart is not used, whatever wrote it, nor allowed so")
    func clashesInFiles() async throws {
        let server = { (name: String) in #"{"name":"\#(name)","kind":"mcp","server":{"url":"https://x.example/mcp"}}"# }
        for pair in [("primrose", "primrose.landing"), ("primrose_landing", "primrose.landing")] {
            try #"{"version":2,"connections":[\#(server(pair.0)),\#(server(pair.1))]}"#
                .write(to: liveFile, atomically: true, encoding: .utf8)
            #expect(await config.snapshot().fileProblem != nil, "\(pair)")
        }

        // An editor puts the new one in the file while the old one still runs from what was allowed.
        try #"{"version":2,"connections":[\#(server("primrose.landing"))]}"#
            .write(to: liveFile, atomically: true, encoding: .utf8)
        try #"{"version":2,"connections":[\#(server("primrose_landing"))]}"#
            .write(to: allowedFile, atomically: true, encoding: .utf8)
        await #expect(
            throws: ConnectionsConfigError.nameProblem(
                .sameForAgents(other: "primrose_landing", as: "primrose_landing")
            )
        ) {
            try await config.allow("primrose.landing", shown: http("primrose.landing"))
        }
    }

    @Test("A run never gets two servers an agent knows by one name")
    func launchRefusesClash() async throws {
        await #expect(throws: ConnectionRefusal.sameForAgents("primrose.landing", "primrose_landing")) {
            _ = try await config.agentServers(named: ["primrose.landing", "primrose_landing"], program: "/x")
        }
    }

    @Test("A connection whose name in its folder agents would mix up with another stays outside folders")
    func moveIntoNamesKeepsClashesOut() async throws {
        let server = { (name: String) in #"{"name":"\#(name)","kind":"mcp","server":{"url":"https://x.example/mcp"}}"# }
        let folders = #"[{"name":"Primrose","connections":["landing"]}]"#
        try #"{"version":1,"connections":[\#(server("primrose_landing")),\#(server("landing"))],"folders":\#(folders)}"#
            .write(to: liveFile, atomically: true, encoding: .utf8)
        let migration = try #require(try await config.moveFoldersIntoNames())
        #expect(migration.connections.isEmpty)
        let snapshot = await config.snapshot()
        #expect(snapshot.fileProblem == nil)
        #expect(Set(snapshot.entries.map(\.name)) == ["primrose_landing", "landing"])
    }

    // MARK: - Order

    @Test("A file of an earlier Drakkar keeps the order its list had; the first write keeps it, a new row after rows")
    func earlierOrder() async throws {
        let server = { (name: String) in #"{"name":"\#(name)","kind":"mcp","server":{"url":"https://x.example/mcp"}}"# }
        let secret = #"{"name":"API_KEY","kind":"secret"}"#
        let folders = #"[{"name":"stage","connections":["zulu","bravo"]},{"name":"prod","connections":[]}]"#
        try
            #"{"version":1,"connections":[\#(secret),\#(server("zulu")),\#(server("alpha")),\#(server("bravo"))],"folders":\#(folders)}"#
            .write(to: liveFile, atomically: true, encoding: .utf8)
        _ = try await config.moveFoldersIntoNames()

        let before = await config.snapshot()
        #expect(before.order == [.connection("alpha"), .connection("API_KEY"), .folder("prod"), .folder("stage")])
        #expect(before.folders.first { $0.name == "stage" }?.connections == ["stage.bravo", "stage.zulu"])

        _ = try await config.saveFromForm(http("aaa"), replacing: nil)
        let after = await config.snapshot()
        let rows: [ConnectionListItem] = [.connection("alpha"), .connection("API_KEY"), .connection("aaa")]
        #expect(after.order == rows + [.folder("prod"), .folder("stage")])
        #expect(after.folders == before.folders)
        #expect(try text(liveFile).contains(#""order""#))
    }

    @Test("Rows move among rows and folders among folders, the order persists, and new ones come last in their part")
    func movesPersist() async throws {
        for name in ["tracker", "token", "prod"] { _ = try await config.saveFromForm(http(name), replacing: nil) }
        try await config.addFolder("primrose", moving: "prod")
        try await config.move(.connection("token"), to: ConnectionListPlace(before: .connection("tracker")))
        try await config.move(.folder("primrose"), to: ConnectionListPlace(before: .connection("token")))
        try await config.move(
            .connection("tracker"),
            to: ConnectionListPlace(folder: "primrose", before: .connection("primrose.prod"))
        )
        _ = try await config.saveFromForm(http("late"), replacing: nil)
        try await config.addFolder("stage")

        let again = ConnectionsConfig(folder: AppSupportFolder(url: temp.url), keychain: FakeKeychain())
        let snapshot = await again.snapshot()
        // The folder put above token stays under the rows outside folders.
        #expect(snapshot.order == [.connection("token"), .connection("late"), .folder("primrose"), .folder("stage")])
        #expect(snapshot.folders.first?.connections == ["primrose.tracker", "primrose.prod"])
        #expect(snapshot.listed.map(\.name) == ["token", "late", "primrose.tracker", "primrose.prod"])

        await #expect(throws: ConnectionsConfigError.noSuchFolder("gone")) {
            try await config.move(.folder("gone"), to: ConnectionListPlace())
        }
        await #expect(throws: ConnectionsConfigError.noSuchFolder("gone")) {
            try await config.move(.connection("token"), to: ConnectionListPlace(folder: "gone"))
        }
    }

    @Test("Remove from Folder puts the row last of those outside folders; a deleted folder's rows follow them")
    func outOfFolder() async throws {
        for name in ["a", "b", "c", "d"] { _ = try await config.saveFromForm(http(name), replacing: nil) }
        try await config.addFolder("f", moving: "a")
        try await config.file("b", in: "f")
        try await config.move(.connection("c"), to: ConnectionListPlace())
        try await config.move(.folder("f"), to: ConnectionListPlace(before: .connection("c")))
        #expect(await config.snapshot().order == [.connection("d"), .connection("c"), .folder("f")])

        try await config.file("f.a", in: nil)
        #expect(await config.snapshot().order == [.connection("d"), .connection("c"), .connection("a"), .folder("f")])

        try await config.removeFolder("f")
        #expect(
            await config.snapshot().order == [.connection("d"), .connection("c"), .connection("a"), .connection("b")]
        )
    }

    @Test("A deleted connection put back returns to where it stood")
    func restoreAtPlace() async throws {
        for name in ["a", "b", "c"] { _ = try await config.saveFromForm(http(name), replacing: nil) }
        let snapshot = await config.snapshot()
        let place = try #require(snapshot.layout.place(of: .connection("b")))
        let entry = try #require(snapshot.entry(named: "b"))
        try await config.remove("b")
        #expect(await config.snapshot().order == [.connection("a"), .connection("c")])
        try await config.restore(entry, at: place)
        #expect(await config.snapshot().order == [.connection("a"), .connection("b"), .connection("c")])
    }
}
