import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarMachineLink
@testable import DrakkarRemote

/// A server where Drakkar was installed again: its page says so with Use this server…, whose sheet takes the new
/// install for the server, which connects to it and goes through the setup again.
extension ServerMachinesTests {
    @Test func aServerInstalledAgainIsTakenWithUseThisServerAndSetUpAgain() async throws {
        await host.tell(home: "/root")
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        var saved = SavedServer(
            name: "HardBox",
            address: "root@203.0.113.148",
            hostId: "old-install",
            syncConnections: true,
            setupFinished: true
        )
        saved[.claude]?.signInMethod = .account
        saved.setupCardDone = true
        saved.known = ServerFacts(
            system: "Ubuntu 24.04",
            architecture: "aarch64",
            hostBuild: "0.0.0+2c7ef7f",
            agents: [.claude: ServerAgentFacts(version: "2.1.96", account: "me@example.com")],
            hasGitKey: true,
            commits: "Me · me@example.com"
        )
        let (machines, store) = machines(MemoryList(MachineList(client: "mac-1", servers: [saved])))
        store.start()
        #expect(await eventually { machines.model.servers.first?.health == .failed(.reinstalled) })
        let server = try #require(machines.model.servers.first)
        #expect(server.health.word == "new Drakkar install")
        // What the old install told is not the server's any more: only the build of the host that answers.
        let detail = try #require(machines.model.details["HardBox"])
        #expect(detail.hostVersion == "100")
        #expect(detail.system == nil && detail.architecture == nil && detail.agents.isEmpty)
        #expect(detail.git == nil && detail.commits == nil)
        #expect(server.rows(detail).map(\.label) == ["Drakkar host"])
        #expect(!server.headline(detail).contains("Ubuntu") && !server.headline(detail).contains("aarch64"))
        #expect(!server.takesActions)
        #expect(server.tooltip(MachineDetail()) == "New Drakkar install on HardBox")
        let banner = try #require(server.banner(machines.model.details["HardBox"] ?? MachineDetail()))
        #expect(banner.look == .error)
        #expect(banner.title == "New Drakkar install on HardBox")
        #expect(banner.action == MachineFactRow.Link("Use this server…", .askToUseServer("HardBox")))
        #expect(banner.other == MachineFactRow.Link("Remove machine…", .askToRemove("HardBox")))
        #expect(machines.bell.rows.map(\.title) == ["HardBox: new Drakkar install"])

        machines.perform(.askToRemove("HardBox"))
        #expect(machines.model.removing == "HardBox")
        machines.model.cancelRemove()
        machines.perform(.askToUseServer("HardBox"))
        #expect(machines.model.usingServer == "HardBox")
        machines.model.cancelUseServer()
        #expect(machines.model.usingServer == nil)
        #expect(store.server(named: "HardBox")?.hostId == "old-install")

        machines.perform(.askToUseServer("HardBox"))
        machines.model.confirmUseServer()
        #expect(machines.model.usingServer == nil)
        // The server is the new install's, which it connects to: its setup is not done there.
        #expect(await eventually { machines.model.servers.first?.health == .attention(.setupUnfinished) })
        let taken = try #require(store.server(named: "HardBox"))
        #expect(taken.hostId == "server-1")
        #expect(taken.syncConnections)
        #expect(!taken.setupFinished && taken[.claude]?.signInMethod == nil && taken.setupCardDone == nil)
        #expect(await eventually { store.reached["HardBox"]?.hostId == HostID(rawValue: "server-1") })
        #expect(machines.bell.rows.allSatisfy { $0.kind != .problem })
        #expect(await eventually { machines.setup != nil })
        #expect(machines.setup?.name == "HardBox")
        #expect(machines.setup?.model.step == .requirements)
        machines.closeSetup(startingLink: false)
        await store.stop()
    }

    @Test func aServerWithANewerDrakkarAsksForTheUpdateOfThisMacEverywhere() async throws {
        await host.tell(home: "/root")
        let saved = SavedServer(name: "dev-1", address: "me@dev-1", hostId: "server-1", setupFinished: true)
        let (machines, store) = machines(
            MemoryList(MachineList(client: "mac-1", servers: [saved])),
            build: "12.1.0+b"
        )
        store.start()
        let newer = NewerServer(server: "100", mac: "12.1.0")
        #expect(await eventually { machines.model.servers.first?.health == .failed(.serverIsNewer(newer)) })
        #expect(machines.marks.links["dev-1"] == .serverIsNewer(newer))
        #expect(seen.told.isEmpty)
        let server = try #require(machines.model.servers.first)
        let banner = try #require(server.banner(MachineDetail()))
        let row = try #require(machines.bell.rows.first)
        #expect(banner.action?.action == .updateDrakkar && row.request == .updateDrakkar)
        machines.perform(.updateDrakkar)
        #expect(seen.updateChecks == 1)
        await store.stop()
    }

    @Test func aServerWhoseFolderWasOnlyReadShowsNoVersionOfItsHost() {
        var kept = MachineDetail()
        kept.port = 2200
        kept.hostVersion = "0.0.0+2c7ef7f"
        kept.system = "Ubuntu 24.04"
        kept.uptime = "3 days"
        kept.git = .noKey
        kept.sync = SyncFacts(connections: true, synced: nil, instructions: true, instructed: [.claude])
        let shown = ServerMachines.facts(of: .init(id: nil), keeping: kept)
        #expect(shown.hostVersion == nil && shown.system == nil && shown.uptime == nil && shown.git == nil)
        #expect(shown.port == 2200 && shown.sync == kept.sync)
        let server = MachineSummary(name: "HardBox", address: "root@203.0.113.148", health: .failed(.reinstalled))
        #expect(server.rows(shown).isEmpty)
    }

    @Test func useThisServerOfAServerThatDoesNotReadAsInstalledAgainDoesNothing() async throws {
        try await host.answer("notices.list", with: Self.page(events: 0, waiting: 0, complete: true))
        let saved = SavedServer(name: "dev-1", address: "me@dev-1", hostId: "server-1", setupFinished: true)
        let (machines, store) = machines(MemoryList(MachineList(client: "mac-1", servers: [saved])))
        store.start()
        #expect(await eventually { machines.model.servers.first?.health == .online })
        machines.perform(.askToUseServer("dev-1"))
        #expect(machines.model.usingServer == nil)
        machines.perform(.useServer("dev-1"))
        #expect(store.server(named: "dev-1")?.setupFinished == true)
        #expect(machines.setup == nil && machines.opening == nil)
        await store.stop()
    }
}
