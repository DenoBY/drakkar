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
        { "client" : "mac-1", "servers" : { "dev-1" : "me@dev-1" }, "version" : 2 }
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

    /// A list with a key and a server field of a newer Drakkar, and a server whose address is not text.
    private static let withStrangers = """
        {
          "client" : "mac-1",
          "future" : { "on" : true },
          "servers" : [
            { "address" : "me@dev-1", "colour" : "red", "keyFile" : "~/.ssh/dev", "name" : "dev-1", "port" : 22,
              "setupFinished" : true, "syncConnections" : false, "syncInstructions" : true },
            { "address" : 5, "name" : "dev-x" },
            { "address" : 6, "name" : "dev-2" }
          ],
          "version" : 2
        }
        """

    @Test func aServerThatDoesNotReadCostsOnlyItselfAndASaveKeepsWhatItDoesNotKnow() async throws {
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
        #expect(saved["future"] == ["on": true])
        let servers = try #require(saved["servers"]?.arrayValue)
        #expect(servers.compactMap { $0["name"]?.stringValue } == ["dev-1", "dev-2", "dev-x"])
        #expect(servers[0]["colour"] == "red")
        #expect(servers[0]["port"] == 2222)
        #expect(servers[0]["keyFile"] == nil)
        #expect(servers[1]["address"] == "me@dev-2")
        #expect(servers[2] == ["address": 5, "name": "dev-x"])
        #expect(await FileMachineList(folder: app).load() == list)
    }

    @Test func aServersProxyOfANewerDrakkarStaysUntilChangedHere() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        let file = folder.url.appending(path: "machines.json")
        let proxy: JSONValue = ["mode": "pac", "fields": ["address": "http://p:1"], "script": "http://pac"]
        let written: JSONValue = [
            "version": .number(Double(FileMachineList.currentVersion)), "client": "mac-1",
            "servers": [
                [
                    "name": "dev-1", "address": "me@dev-1", "port": 22, "syncInstructions": true,
                    "syncConnections": false, "setupFinished": true, "proxy": proxy,
                ]
            ],
        ]
        try JSONEncoder().encode(written).write(to: file)
        let store = FileMachineList(folder: app)

        var list = await store.load()
        list.servers[0].port = 2222
        try await store.save(list)
        var saved = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
        #expect(saved["servers"]?.arrayValue?.first?["proxy"] == proxy)
        #expect(saved["servers"]?.arrayValue?.first?["port"] == 2222)

        list.servers[0].proxy = ServerProxySetting(mode: .none)
        try await store.save(list)
        saved = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
        #expect(saved["servers"]?.arrayValue?.first?["proxy"]?["mode"] == "none")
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
}
