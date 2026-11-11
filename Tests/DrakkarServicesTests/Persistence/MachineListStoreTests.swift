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
