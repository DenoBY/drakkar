import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite(.hangGuard)
struct MachineListStoreTests {
    @Test func aSavedListReadsBackAndABrokenOneIsSetAside() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        let fresh = await FileMachineList(folder: app).load()
        #expect(fresh.servers.isEmpty)
        #expect(!fresh.client.isEmpty)

        var server = SavedServer(name: "dev-1", address: "me@dev-1", port: 2222, configHost: "dev-1", hostId: "h1")
        server.lastSeen = Date(timeIntervalSince1970: 1_800_000_000)
        let list = MachineList(client: "mac-1", servers: [server])
        try await FileMachineList(folder: app).save(list)
        #expect(await FileMachineList(folder: app).load() == list)

        let file = folder.url.appending(path: "machines.json")
        try Data("{".utf8).write(to: file)
        #expect(await FileMachineList(folder: app).load().servers.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.url.appending(path: "machines.broken.json").path))
    }

    /// A list of the first layout, without a version.
    private static let firstLayout = """
        {
          "client" : "mac-1",
          "servers" : [
            { "address" : "me@dev-1", "name" : "dev-1", "port" : 22, "setupFinished" : false,
              "syncConnections" : true, "syncInstructions" : true }
          ]
        }
        """

    /// A list of another layout stays byte for byte: the Mac goes by its id, without servers, and saves nothing.
    @Test func aListOfAnotherLayoutIsLeftAsItIs() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        let file = folder.url.appending(path: "machines.json")
        try Data(Self.firstLayout.utf8).write(to: file)
        #expect(FileMachineList.thisMacId(in: app) == "mac-1")
        let store = FileMachineList(folder: app)
        let list = await store.load()
        #expect(list.client == "mac-1")
        #expect(list.servers.isEmpty)
        try await store.save(MachineList(client: "mac-1", servers: [SavedServer(name: "dev-2", address: "me@dev-2")]))
        #expect(try Data(contentsOf: file) == Data(Self.firstLayout.utf8))
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.url.path(percentEncoded: false))
        #expect(files == ["machines.json"])
    }

    @Test func aListThatCannotBeReadIsLeftAsItIs() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        let list = MachineList(client: "mac-1", servers: [SavedServer(name: "dev-1", address: "me@dev-1")])
        try await FileMachineList(folder: app).save(list)
        let file = folder.url.appending(path: "machines.json")
        let saved = try Data(contentsOf: file)
        let path = file.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
        _ = FileMachineList.thisMacId(in: app)
        let store = FileMachineList(folder: app)
        #expect(await store.load().servers.isEmpty)
        try await store.save(MachineList(client: "mac-2"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        #expect(try Data(contentsOf: file) == saved)
        #expect(await FileMachineList(folder: app).load() == list)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.url.path(percentEncoded: false))
        #expect(files == ["machines.json"])
    }

    /// A list of this layout whose servers are not a list.
    private static let brokenBody = """
        { "client" : "mac-1", "servers" : { "dev-1" : "me@dev-1" }, "version" : 3 }
        """

    @Test func aListWhoseBodyDoesNotReadKeepsItsIdAndIsLeftAsItIs() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        let file = folder.url.appending(path: "machines.json")
        try Data(Self.brokenBody.utf8).write(to: file)

        #expect(FileMachineList.thisMacId(in: app) == "mac-1")
        let store = FileMachineList(folder: app)
        let list = await store.load()
        try await store.save(MachineList(client: "mac-1", servers: [SavedServer(name: "dev-2", address: "me@dev-2")]))

        #expect(list.client == "mac-1")
        #expect(list.servers.isEmpty)
        #expect(try Data(contentsOf: file) == Data(Self.brokenBody.utf8))
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.url.path(percentEncoded: false))
        #expect(files == ["machines.json"])
    }

    /// A list with a key and a server field this Drakkar does not know, and servers whose address is not text.
    private static let withStrangers = """
        {
          "client" : "mac-1",
          "future" : { "on" : true },
          "servers" : [
            { "address" : "me@dev-1", "colour" : "red", "keyFile" : "~/.ssh/dev", "name" : "dev-1", "port" : 22,
              "setUpAgents" : { "claude" : { "syncsInstructions" : true } }, "setupFinished" : true,
              "syncConnections" : false },
            { "address" : 5, "name" : "dev-x" },
            { "address" : 6, "name" : "dev-2" }
          ],
          "version" : 3
        }
        """

    @Test("A list kept when Claude Code was the only agent gives each server Claude Code, signed in as it was")
    func listOfOneAgent() async throws {
        let folder = try TempFolder()
        try Data(
            #"""
            {"client": "mac-1", "version": 2, "servers": [
              {"name": "dev-1", "address": "me@dev-1", "port": 22, "signInMethod": "token",
               "tokenSince": "2026-05-09T06:13:20Z", "syncInstructions": false, "syncConnections": true,
               "setupFinished": true, "known": {"system": "Ubuntu 24.04", "claudeVersion": "2.1.96", "account": "me@example.com"}},
              {"name": "pi", "address": "me@pi", "port": 22, "syncInstructions": true, "syncConnections": false,
               "setupFinished": false, "known": {"system": "Debian 12"}}
            ]}
            """#.utf8
        ).write(to: folder.url.appending(path: "machines.json"))
        let servers = await FileMachineList(folder: AppSupportFolder(url: folder.url)).load().servers
        #expect(servers.map(\.agents) == [[.claude], [.claude]])
        let first = try #require(servers.first)
        let since = try Date("2026-05-09T06:13:20Z", strategy: .iso8601)
        #expect(first[.claude] == SavedServerAgent(signInMethod: .token, tokenSince: since, syncsInstructions: false))
        #expect(first.syncConnections && first.setupFinished)
        let told = ServerAgentFacts(version: "2.1.96", account: "me@example.com")
        #expect(first.known == ServerFacts(system: "Ubuntu 24.04", agents: [.claude: told]))
        #expect(servers.last?[.claude] == SavedServerAgent())
        #expect(servers.last?.known == ServerFacts(system: "Debian 12"))
    }

    @Test func aServerThatDoesNotReadCostsOnlyItselfAndASaveDropsKeysItDoesNotKnow() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        let file = folder.url.appending(path: "machines.json")
        try Data(Self.withStrangers.utf8).write(to: file)
        let store = FileMachineList(folder: app)

        var list = await store.load()
        #expect(list.servers.map(\.name) == ["dev-1"])
        list.servers[0].port = 2222
        list.servers[0].keyFile = nil
        list.servers.append(SavedServer(name: "dev-2", address: "me@dev-2"))
        try await store.save(list)

        let saved = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
        #expect(saved["future"] == nil)
        let servers = try #require(saved["servers"]?.arrayValue)
        #expect(servers.compactMap { $0["name"]?.stringValue } == ["dev-1", "dev-2", "dev-x"])
        #expect(servers[0]["colour"] == nil)
        #expect(servers[0]["port"] == 2222)
        #expect(servers[0]["keyFile"] == nil)
        #expect(servers[1]["address"] == "me@dev-2")
        #expect(servers[2] == ["address": 5, "name": "dev-x"])
        #expect(await FileMachineList(folder: app).load() == list)
    }

    @Test func thisMacKeepsItsIdOnEveryLaunchAndTheStoreReadsTheSame() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        let first = FileMachineList.thisMacId(in: app)
        #expect(!first.isEmpty)
        #expect(FileMachineList.thisMacId(in: app) == first)
        #expect(await FileMachineList(folder: app).load().client == first)

        let server = SavedServer(name: "dev-1", address: "me@dev-1")
        try await FileMachineList(folder: app).save(MachineList(client: first, servers: [server]))
        #expect(FileMachineList.thisMacId(in: app) == first)
        #expect(await FileMachineList(folder: app).load().servers == [server])

        // A list that does not read is set aside, and the Mac starts over with a new id the store then reads.
        try Data("{".utf8).write(to: folder.url.appending(path: "machines.json"))
        let next = FileMachineList.thisMacId(in: app)
        #expect(next != first)
        #expect(await FileMachineList(folder: app).load().client == next)
    }

    private func folderWithARemovedServer() async throws -> (TempFolder, AppSupportFolder) {
        let folder = try TempFolder()
        for host in ["mac-1", "h1", "gone"] { _ = try folder.write("{}", to: "machines/\(host)/cache.json") }
        let app = AppSupportFolder(url: folder.url)
        let server = SavedServer(name: "dev-1", address: "me@dev-1", hostId: "h1")
        try await FileMachineList(folder: app).save(MachineList(client: "mac-1", servers: [server]))
        return (folder, app)
    }

    @Test func aFolderLeftOfAServerNoLongerInTheListIsNamed() async throws {
        let (folder, app) = try await folderWithARemovedServer()
        #expect(FileMachineList.removedHosts(in: app) == [HostID(rawValue: "gone")])
        try FileManager.default.removeItem(at: folder.url.appending(path: "machines"))
        #expect(FileMachineList.removedHosts(in: app).isEmpty)
    }

    @Test(arguments: [
        "{", #"{"version": 4, "client": "mac-1", "servers": []}"#, #"{"version": 1, "client": "mac-1", "servers": []}"#,
        #"{"version": 3, "client": "mac-1", "servers": [{"name": "dev-2"}]}"#,
    ])
    func aListThatDoesNotReadWholeNamesNoServerRemoved(_ list: String) async throws {
        let (folder, app) = try await folderWithARemovedServer()
        _ = try folder.write(list, to: "machines.json")
        #expect(FileMachineList.removedHosts(in: app).isEmpty)

        // A broken or older list is set aside now, and an empty one begun.
        _ = FileMachineList.thisMacId(in: app)
        #expect(FileMachineList.removedHosts(in: app).isEmpty)
    }

    @Test func aMissingListOrAServerWithNoHostYetNamesNoServerRemoved() async throws {
        let (folder, app) = try await folderWithARemovedServer()
        try await FileMachineList(folder: app).save(
            MachineList(client: "mac-1", servers: [SavedServer(name: "dev-2", address: "me@dev-2")])
        )
        #expect(FileMachineList.removedHosts(in: app).isEmpty)
        try FileManager.default.removeItem(at: folder.url.appending(path: "machines.json"))
        #expect(FileMachineList.removedHosts(in: app).isEmpty)
    }
}
