import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("The folders of connections.json")
struct ConnectionFoldersConfigTests {
    private let temp: TempFolder
    private let config: ConnectionsConfig

    init() throws {
        temp = try TempFolder()
        config = ConnectionsConfig(folder: AppSupportFolder(url: temp.url), keychain: FakeKeychain())
    }

    private var liveFile: URL { temp.url.appending(path: ConnectionsConfig.fileName) }
    private var allowedFile: URL { temp.url.appending(path: ConnectionsConfig.allowedFileName) }

    private func http(_ name: String, _ url: String = "https://x.example/mcp") -> Connection {
        Connection(name: name, kind: .mcpHTTP(MCPHTTPServer(url: url)))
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

        _ = try await config.saveFromForm(http("chats"), replacing: nil)
        #expect(!(try text(liveFile)).contains("folders"))
    }

    @Test("Folders are made, renamed and deleted, empty ones kept; a blank name or one taken in any case is refused")
    func addRenameDelete() async throws {
        _ = try await config.saveFromForm(http("logs"), replacing: nil)
        try await config.addFolder("  Prod  ")
        try await config.addFolder("Empty")
        #expect(await config.snapshot().folders == [ConnectionFolder(name: "Prod"), ConnectionFolder(name: "Empty")])

        await #expect(throws: ConnectionsConfigError.invalidFolderName) { try await config.addFolder("   ") }
        await #expect(throws: ConnectionsConfigError.folderTaken("prod")) { try await config.addFolder("prod") }
        await #expect(throws: ConnectionsConfigError.folderTaken("empty")) {
            try await config.renameFolder("Prod", to: "empty")
        }

        try await config.file("logs", in: "Prod")
        try await config.renameFolder("Prod", to: "prod")
        #expect(await config.snapshot().folder(of: "logs") == "prod")

        try await config.removeFolder("prod")
        let after = await config.snapshot()
        #expect(after.folders == [ConnectionFolder(name: "Empty")])
        #expect(after.entry(named: "logs") != nil)
        await #expect(throws: ConnectionsConfigError.noSuchFolder("prod")) { try await config.removeFolder("prod") }
    }

    @Test("A connection moves between folders and out, and a new folder can take it as it is made")
    func move() async throws {
        _ = try await config.saveFromForm(http("logs"), replacing: nil)
        try await config.addFolder("Prod", moving: "logs")
        #expect(await config.snapshot().folder(of: "logs") == "Prod")

        try await config.addFolder("Stage")
        try await config.file("logs", in: "Stage")
        let moved = await config.snapshot()
        #expect(moved.folder(of: "logs") == "Stage")
        #expect(moved.folders.first { $0.name == "Prod" }?.connections == [])

        try await config.file("logs", in: nil)
        #expect(await config.snapshot().folder(of: "logs") == nil)
        #expect(await config.snapshot().order == [.folder("Prod"), .folder("Stage"), .connection("logs")])

        await #expect(throws: ConnectionsConfigError.noSuchFolder("Gone")) { try await config.file("logs", in: "Gone") }
        await #expect(throws: ConnectionsConfigError.noSuchConnection("nope")) {
            try await config.file("nope", in: "Prod")
        }
        await #expect(throws: ConnectionsConfigError.noSuchConnection("nope")) {
            try await config.addFolder("New", moving: "nope")
        }
    }

    @Test("A connection keeps its folder through a save, an agent's change, Allow and a rename; a delete forgets it")
    func keptThroughChanges() async throws {
        let logs = http("logs")
        _ = try await config.saveFromForm(logs, replacing: nil)
        try await config.addFolder("Prod", moving: "logs")

        _ = try await config.saveFromForm(http("logs", "https://y.example/mcp"), replacing: logs)
        try await config.propose(http("logs", "https://z.example/mcp"))
        try await config.allow("logs", shown: http("logs", "https://z.example/mcp"))
        #expect(await config.snapshot().folder(of: "logs") == "Prod")
        #expect(!(try text(allowedFile)).contains("folders"))

        try await config.rename("logs", to: "edge-logs")
        #expect(await config.snapshot().folders == [ConnectionFolder(name: "Prod", connections: ["edge-logs"])])

        let entry = try #require(await config.snapshot().entry(named: "edge-logs"))
        try await config.remove("edge-logs")
        #expect(await config.snapshot().folders == [ConnectionFolder(name: "Prod")])
        try await config.restore(entry, at: ConnectionListPlace(folder: "Prod"))
        #expect(await config.snapshot().folder(of: "edge-logs") == "Prod")
    }

    @Test("Folders persist in connections.json and a fresh read finds them")
    func persisted() async throws {
        _ = try await config.saveFromForm(http("logs"), replacing: nil)
        try await config.addFolder("Prod", moving: "logs")
        try await config.addFolder("Empty")

        let again = ConnectionsConfig(folder: AppSupportFolder(url: temp.url), keychain: FakeKeychain())
        let snapshot = await again.snapshot()
        #expect(snapshot.folders.map(\.name) == ["Prod", "Empty"])
        #expect(snapshot.folder(of: "logs") == "Prod")
    }

    @Test("A broken or doubled folders block made by hand costs no connection")
    func handEdited() async throws {
        let server = #"{"name":"logs","kind":"mcp","server":{"url":"https://x.example/mcp"}}"#
        try #"{"version":1,"connections":[\#(server)],"folders":"oops"}"#
            .write(to: liveFile, atomically: true, encoding: .utf8)
        var snapshot = await config.snapshot()
        #expect(snapshot.fileProblem == nil && snapshot.entries.count == 1 && snapshot.folders.isEmpty)

        let folders =
            #"[{"name":"A","connections":["logs"]},{"name":"a","connections":[]},"#
            + #"{"name":" ","connections":[]},{"name":"B","connections":["logs"]}]"#
        try #"{"version":1,"connections":[\#(server)],"folders":\#(folders)}"#
            .write(to: liveFile, atomically: true, encoding: .utf8)
        snapshot = await config.snapshot()
        #expect(
            snapshot.folders == [ConnectionFolder(name: "A", connections: ["logs"]), ConnectionFolder(name: "B")]
        )
    }

    // MARK: - Order

    @Test("A file of an earlier Drakkar keeps the order its list had; the first write keeps it, a new connection last")
    func earlierOrder() async throws {
        let server = { (name: String) in #"{"name":"\#(name)","kind":"mcp","server":{"url":"https://x.example/mcp"}}"# }
        let secret = #"{"name":"API_KEY","kind":"secret"}"#
        let folders = #"[{"name":"stage","connections":["zulu","bravo"]},{"name":"Prod","connections":[]}]"#
        try #"{"version":1,"connections":[\#(secret),\#(server("zulu")),\#(server("alpha")),\#(server("bravo"))],"folders":\#(folders)}"#
            .write(to: liveFile, atomically: true, encoding: .utf8)

        let before = await config.snapshot()
        #expect(before.order == [.connection("alpha"), .connection("API_KEY"), .folder("Prod"), .folder("stage")])
        #expect(before.folders.first { $0.name == "stage" }?.connections == ["bravo", "zulu"])

        _ = try await config.saveFromForm(http("aaa"), replacing: nil)
        let after = await config.snapshot()
        #expect(after.order == before.order + [.connection("aaa")])
        #expect(after.folders == before.folders)
        #expect(try text(liveFile).contains(#""order""#))
    }

    @Test("Rows and folders move anywhere, the order persists, and new folders and connections come last")
    func movesPersist() async throws {
        for name in ["tracker", "token", "prod"] { _ = try await config.saveFromForm(http(name), replacing: nil) }
        try await config.addFolder("Primrose", moving: "prod")
        try await config.move(.connection("token"), to: ConnectionListPlace(before: .connection("tracker")))
        try await config.move(.folder("Primrose"), to: ConnectionListPlace(before: .connection("token")))
        try await config.move(.connection("tracker"), to: ConnectionListPlace(folder: "Primrose", before: .connection("prod")))
        _ = try await config.saveFromForm(http("late"), replacing: nil)
        try await config.addFolder("Stage")

        let again = ConnectionsConfig(folder: AppSupportFolder(url: temp.url), keychain: FakeKeychain())
        let snapshot = await again.snapshot()
        #expect(snapshot.order == [.folder("Primrose"), .connection("token"), .connection("late"), .folder("Stage")])
        #expect(snapshot.folders.first?.connections == ["tracker", "prod"])
        #expect(snapshot.listed.map(\.name) == ["tracker", "prod", "token", "late"])

        await #expect(throws: ConnectionsConfigError.noSuchFolder("Gone")) {
            try await config.move(.folder("Gone"), to: ConnectionListPlace())
        }
        await #expect(throws: ConnectionsConfigError.noSuchFolder("Gone")) {
            try await config.move(.connection("token"), to: ConnectionListPlace(folder: "Gone"))
        }
    }

    @Test("Remove from Folder puts the row right under its folder; a deleted folder leaves its rows where it stood")
    func outOfFolder() async throws {
        for name in ["a", "b", "c"] { _ = try await config.saveFromForm(http(name), replacing: nil) }
        try await config.addFolder("F", moving: "a")
        try await config.file("b", in: "F")
        try await config.move(.connection("c"), to: ConnectionListPlace())
        try await config.move(.folder("F"), to: ConnectionListPlace(before: .connection("c")))
        #expect(await config.snapshot().order == [.folder("F"), .connection("c")])

        try await config.file("a", in: nil)
        #expect(await config.snapshot().order == [.folder("F"), .connection("a"), .connection("c")])

        try await config.removeFolder("F")
        #expect(await config.snapshot().order == [.connection("b"), .connection("a"), .connection("c")])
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
