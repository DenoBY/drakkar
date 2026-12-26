import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The servers of the machine list: kept on disk, each with its link, stopped with the app.
@MainActor
@Suite(.hangGuard)
struct MachineStoreServerTests {
    /// A machine list in memory that counts its saves; with `gate`, a read waits until it opens.
    actor MemoryList: MachineListStore {
        var list: MachineList
        private(set) var saves = 0
        private let gate: Latch?

        init(_ list: MachineList, gate: Latch? = nil) {
            self.list = list
            self.gate = gate
        }

        func load() async -> MachineList {
            await gate?.wait()
            return list
        }

        func save(_ list: MachineList) {
            self.list = list
            saves += 1
        }
    }

    /// A link that counts what it was asked.
    actor CountingLink: ServerLink {
        nonisolated let client = HostClient(
            identity: HostClient.Identity(
                build: "1",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        private(set) var starts = 0
        private(set) var stops = 0
        private(set) var reconnects = 0

        func start() { starts += 1 }
        func reconnectNow() { reconnects += 1 }
        func stop() { stops += 1 }
    }

    final class Made {
        var links: [String: CountingLink] = [:]
        var clients: [String] = []
    }

    func store(_ list: MemoryList, made: Made) -> MachineStore {
        let machines = MachineStore(thisMac: .inProcess())
        machines.keepServers(in: list) { saved, client in
            let link = CountingLink()
            made.links[saved.name] = link
            made.clients.append(client)
            return link
        }
        return machines
    }

    @Test func savedServersGetTheirLinksStartedAndStopped() async throws {
        let list = MemoryList(MachineList(client: "mac-1", servers: [SavedServer(name: "dev-1", address: "me@dev-1")]))
        let made = Made()
        let machines = store(list, made: made)
        machines.start()
        await machines.serversLoaded()
        #expect(machines.servers.map(\.name) == ["dev-1"])
        #expect(machines.clientId == "mac-1")
        #expect(made.clients == ["mac-1"])
        let link = try #require(made.links["dev-1"])
        #expect(await eventually { await link.starts == 1 })
        await machines.stop()
        #expect(await link.stops == 1)
    }

    /// The store takes the consents as read.
    @Test func aConsentTurnedOnBeforeTheSetupFinishedStays() async throws {
        let unfinished = SavedServer(name: "dev-1", address: "me@dev-1", syncConnections: true)
        let finished = SavedServer(name: "dev-2", address: "me@dev-2", syncConnections: true, setupFinished: true)
        let list = MemoryList(MachineList(client: "mac-1", servers: [unfinished, finished]))
        let machines = store(list, made: Made())
        machines.start()
        await machines.serversLoaded()
        #expect(machines.servers.map(\.syncConnections) == [true, true])
        await machines.stop()
        #expect(await list.list.servers.map(\.syncConnections) == [true, true])
    }

    @Test func aNewListKeepsAClientIdFromTheStart() async throws {
        let list = MemoryList(MachineList(client: "fresh"))
        let machines = store(list, made: Made())
        machines.start()
        await machines.serversLoaded()
        await machines.stop()
        #expect(await list.saves >= 1)
        #expect(await list.list.client == "fresh")
    }

    @Test func addUpdateAndRemoveAreSavedInOrder() async throws {
        let list = MemoryList(MachineList(client: "mac-1"))
        let machines = store(list, made: Made())
        machines.start()
        await machines.serversLoaded()
        let link = CountingLink()
        machines.add(SavedServer(name: "dev-4", address: "deploy@dev-4"), link: link)
        #expect(machines.link(of: "dev-4") as? CountingLink === link)
        machines.update("dev-4") {
            $0.hostId = "server-1"
            $0.name = "renamed"
        }
        #expect(machines.server(named: "dev-4")?.hostId == "server-1")
        #expect(machines.freeName(like: "dev-4") == "dev-4-2")
        #expect(machines.freeName(like: "This Mac") == "This Mac-2")
        #expect(machines.freeName(like: "dev-5") == "dev-5")
        await machines.remove("dev-4")
        #expect(machines.servers.isEmpty)
        #expect(await link.stops == 1)
        // Added at launch: a removed server does not stop twice.
        await machines.stop()
        #expect(await link.stops == 1)
        #expect(await list.list.servers.isEmpty)
    }

    @Test func aServerAddedWhileTheListIsReadStaysAndIsSaved() async throws {
        let gate = Latch()
        let saved = SavedServer(name: "dev-1", address: "me@dev-1")
        let list = MemoryList(MachineList(client: "mac-1", servers: [saved]), gate: gate)
        let made = Made()
        let machines = store(list, made: made)
        machines.start()
        let link = CountingLink()
        machines.add(SavedServer(name: "dev-4", address: "deploy@dev-4"), link: link)
        gate.open()
        await machines.serversLoaded()

        #expect(machines.servers.map(\.name) == ["dev-1", "dev-4"])
        #expect(machines.link(of: "dev-4") as? CountingLink === link)
        #expect(made.links.keys.sorted() == ["dev-1"])
        await machines.stop()
        #expect(await list.list.servers.map(\.name) == ["dev-1", "dev-4"])
    }

    @Test func aChangeOfAServerIsOnDiskOnceSaved() async throws {
        let list = MemoryList(MachineList(client: "mac-1"))
        let machines = store(list, made: Made())
        machines.start()
        await machines.serversLoaded()
        machines.add(SavedServer(name: "dev-4", address: "deploy@dev-4"), link: CountingLink())
        machines.update("dev-4") { $0.setupFinished = true }
        await machines.stop()
        #expect(await list.list.servers.first?.setupFinished == true)
    }

    @Test func aRenameMovesTheServerItsLinkAndItsReachToTheNewNameAndSavesIt() async throws {
        let list = MemoryList(MachineList(client: "mac-1"))
        let machines = store(list, made: Made())
        machines.start()
        await machines.serversLoaded()
        let link = CountingLink()
        machines.add(SavedServer(name: "203.0.113.148", address: "root@203.0.113.148", hostId: "server-1"), link: link)
        machines.add(SavedServer(name: "dev-1", address: "me@dev-1"), link: CountingLink())
        let reach = ServerReach(hostId: HostID(rawValue: "server-1"), home: URL(filePath: "/root"))
        machines.noteReached("203.0.113.148", reach)
        var told: [String] = []
        let events = MachineEvents()
        events.renamed = { old, new in told.append("\(old) → \(new)") }
        machines.delegate = events

        #expect(machines.rename("203.0.113.148", to: "DEV-1") == "Another machine is named dev-1.")
        #expect(machines.rename("203.0.113.148", to: "this mac") == "Another machine is named This Mac.")
        #expect(machines.rename("203.0.113.148", to: "box/1") != nil)
        #expect(told.isEmpty)
        #expect(machines.rename("203.0.113.148", to: " hetzner ") == nil)

        #expect(told == ["203.0.113.148 → hetzner"])
        #expect(machines.servers.map(\.name) == ["hetzner", "dev-1"])
        #expect(machines.link(of: "hetzner") as? CountingLink === link)
        #expect(machines.link(of: "203.0.113.148") == nil)
        #expect(machines.reached["hetzner"] == reach)
        #expect(machines.reached["203.0.113.148"] == nil)
        #expect(machines.serverName(of: HostID(rawValue: "server-1")) == "hetzner")
        // Its own name in another case is a rename too.
        #expect(machines.rename("hetzner", to: "Hetzner") == nil)
        #expect(machines.server(named: "Hetzner")?.hostId == "server-1")
        await machines.stop()
        // The link went on through the renames: it stopped only with the store.
        #expect(await link.stops == 1)
        #expect(await list.list.servers.map(\.name) == ["Hetzner", "dev-1"])
    }

    @Test func aNewHostKeepsTheServersNameAndSyncAndDropsWhatLivedInTheOldInstall() async throws {
        let list = MemoryList(MachineList(client: "mac-1"))
        let machines = store(list, made: Made())
        machines.start()
        await machines.serversLoaded()
        var server = SavedServer(
            name: "HardBox",
            address: "root@203.0.113.148",
            keyFile: "~/.ssh/hardbox",
            hostId: "old-install",
            agents: [.claude: SavedServerAgent(syncsInstructions: false)],
            syncConnections: true,
            setupFinished: true
        )
        server[.claude]?.signInMethod = .token
        server[.claude]?.tokenSince = Date()
        server[.codex] = SavedServerAgent(signInMethod: .account, syncsInstructions: false)
        server.setupCardDone = true
        server.setupStep = "git"
        server.known = ServerFacts(
            system: "Ubuntu 24.04",
            agents: [.claude: ServerAgentFacts(account: "me@example.com")],
            hasGitKey: true
        )
        machines.add(server, link: CountingLink())
        var replaced: [HostID] = []
        let events = MachineEvents()
        events.replaced = { replaced.append($0) }
        machines.delegate = events

        machines.takeNewHost(HostID(rawValue: "new-install"), for: "HardBox")

        let taken = try #require(machines.server(named: "HardBox"))
        #expect(taken.hostId == "new-install")
        #expect(taken.address == "root@203.0.113.148")
        #expect(taken.keyFile == "~/.ssh/hardbox")
        #expect(taken.syncConnections && !taken.syncsInstructions)
        // The setup goes again: the sign-in and what the old host told lived there.
        #expect(!taken.setupFinished)
        #expect(taken.setupStep == nil && taken.setupCardDone == nil)
        #expect(taken.agents == [.claude, .codex])
        #expect(taken.agents.allSatisfy { taken[$0]?.signInMethod == nil && taken[$0]?.tokenSince == nil })
        #expect(taken.known == nil)
        #expect(replaced == [HostID(rawValue: "old-install")])
        #expect(machines.serverName(of: HostID(rawValue: "new-install")) == "HardBox")
        #expect(machines.serverName(of: HostID(rawValue: "old-install")) == nil)
        // The same host again changes nothing.
        machines.takeNewHost(HostID(rawValue: "new-install"), for: "HardBox")
        #expect(replaced.count == 1)
        await machines.stop()
        #expect(await list.list.servers.first?.hostId == "new-install")
    }

    @Test func aNewInstallWithoutAnIdYetLeavesTheServerToTheFirstHostThatAnswers() async throws {
        let list = MemoryList(MachineList(client: "mac-1"))
        let machines = store(list, made: Made())
        machines.start()
        await machines.serversLoaded()
        var server = SavedServer(name: "HardBox", address: "root@203.0.113.148", hostId: "old-install")
        server.setupFinished = true
        server.known = ServerFacts(hostBuild: "0.0.0+2c7ef7f")
        machines.add(server, link: CountingLink())
        var replaced: [HostID] = []
        let events = MachineEvents()
        events.replaced = { replaced.append($0) }
        machines.delegate = events

        machines.takeNewHost(nil, for: "HardBox")

        let taken = try #require(machines.server(named: "HardBox"))
        #expect(taken.hostId == nil && taken.known == nil && !taken.setupFinished)
        #expect(replaced == [HostID(rawValue: "old-install")])
        #expect(machines.serverName(of: HostID(rawValue: "old-install")) == nil)
        await machines.stop()
    }
}
