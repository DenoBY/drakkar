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

    /// A list of the first layout, as the build before the consent's fix wrote it: a server whose setup is unfinished
    /// had its consent on without being asked.
    private static let firstLayout = """
        {
          "client" : "mac-1",
          "servers" : [
            { "address" : "me@dev-1", "name" : "dev-1", "port" : 22, "setupFinished" : true,
              "syncConnections" : false, "syncInstructions" : true },
            { "address" : "me@dev-2", "name" : "dev-2", "port" : 22, "setupFinished" : true,
              "syncConnections" : true, "syncInstructions" : false },
            { "address" : "me@dev-3", "name" : "dev-3", "port" : 22, "setupFinished" : false,
              "syncConnections" : true, "syncInstructions" : true }
          ]
        }
        """

    /// A list of the first layout reads with each finished server's consent, an unfinished one's goes off once; the
    /// file is kept beside it as it was and written in the current layout.
    @Test func aListOfTheFirstLayoutIsKeptAsItWasAndUpgradedOnce() async throws {
        let folder = try TempFolder()
        let file = folder.url.appending(path: "machines.json")
        let kept = folder.url.appending(path: "machines.v1.json")
        try Data(Self.firstLayout.utf8).write(to: file)
        let list = await FileMachineList(folder: AppSupportFolder(url: folder.url)).load()
        #expect(list.version == MachineList.currentVersion)
        #expect(list.client == "mac-1")
        #expect(list.servers.map(\.syncConnections) == [false, true, false])
        #expect(list.servers.map(\.syncInstructions) == [true, false, true])
        #expect(try Data(contentsOf: kept) == Data(Self.firstLayout.utf8))
        let written = try String(contentsOf: file, encoding: .utf8)
        #expect(written.contains(#""version" : 2"#))
        // A server added now has not been asked.
        #expect(!SavedServer(name: "dev-4", address: "me@dev-4").syncConnections)
    }

    /// A consent the user turned on in Settings › Machines stays on from launch to launch, the setup unfinished too;
    /// the copy of the first layout is never written again.
    @Test func aConsentGivenBeforeTheSetupFinishedStaysOnEveryLaunch() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        let kept = folder.url.appending(path: "machines.v1.json")
        try Data(Self.firstLayout.utf8).write(to: folder.url.appending(path: "machines.json"))
        var list = await FileMachineList(folder: app).load()
        list.servers[2].syncConnections = true
        try await FileMachineList(folder: app).save(list)
        for _ in 0..<2 {
            let read = await FileMachineList(folder: app).load()
            #expect(read.servers.map(\.syncConnections) == [false, true, true])
            #expect(read.servers[2].setupFinished == false)
        }
        #expect(try Data(contentsOf: kept) == Data(Self.firstLayout.utf8))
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
