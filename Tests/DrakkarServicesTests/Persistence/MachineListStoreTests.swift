import DrakkarCore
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
        server.noticeJournal = UUID()
        server.noticeSeq = 7
        let list = MachineList(client: "mac-1", servers: [server])
        try await FileMachineList(folder: app).save(list)
        #expect(await FileMachineList(folder: app).load() == list)

        let file = folder.url.appending(path: "machines.json")
        try Data("{".utf8).write(to: file)
        #expect(await FileMachineList(folder: app).load().servers.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.url.appending(path: "machines.broken.json").path))
    }

    /// The consent to sync connections is in the list from its first format: a list written then reads with it.
    @Test func aListOfTheFirstFormatKeepsEachServersConsent() async throws {
        let folder = try TempFolder()
        let sample = """
            {
              "client" : "mac-1",
              "servers" : [
                { "address" : "me@dev-1", "name" : "dev-1", "port" : 22, "setupFinished" : true,
                  "syncConnections" : false, "syncInstructions" : true },
                { "address" : "me@dev-2", "name" : "dev-2", "port" : 22, "setupFinished" : true,
                  "syncConnections" : true, "syncInstructions" : false }
              ]
            }
            """
        try Data(sample.utf8).write(to: folder.url.appending(path: "machines.json"))
        let list = await FileMachineList(folder: AppSupportFolder(url: folder.url)).load()
        #expect(list.servers.map(\.syncConnections) == [false, true])
        #expect(list.servers.map(\.syncInstructions) == [true, false])
        // A server not set up yet has not been asked.
        #expect(!SavedServer(name: "dev-3", address: "me@dev-3").syncConnections)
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
