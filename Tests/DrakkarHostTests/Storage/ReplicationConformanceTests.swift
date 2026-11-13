import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// `backlog.position|changes|apply` and `preferences.position|changes|apply`: the replicas of a project's backlog and
/// shared settings on several machines come together through this Mac, every host alike.
extension HostSuites.HostConformanceTests {
    /// A client of `host` named `id`, connected.
    private func replicaClient(_ id: String, of host: any HostUnderTest) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: id, name: id),
                requiresExactBuild: true
            ),
            configuration: .linuxTests
        )
        try await client.connect(over: try await host.connect())
        return client
    }

    /// The project's backlog on this Mac and on the other machine: each machine keys it by its own root.
    private static let onMac = "/Users/me/Projects/sundial"
    private static let onServer = "/srv/sundial"
    private static let created = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Changes the backlog through `storage` with `body` and returns once the host has it.
    private static func change(
        _ storage: HostBacklogStorage,
        _ project: String,
        _ body: (inout Backlog) throws -> Void
    ) async throws {
        let before = try #require(await storage.load(project: project))
        var after = before
        try body(&after)
        storage.keep(after, project: project, previous: before)
        await storage.flush()
    }

    private static func noFailures(_ failures: [HostError?]) -> Bool {
        failures.allSatisfy { $0 == nil }
    }

    /// Keeps hosts in this process alive to here: a client holds no engine, and one let go stops answering.
    private static func keepRunning(_ hosts: InProcessHost...) {
        withExtendedLifetime(hosts) {}
    }

    @Test(arguments: HostKind.allCases)
    func backlogsOfTwoMachinesComeTogetherFieldByField(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let macHost = InProcessHost()
            let macClient = try await replicaClient("mac", of: macHost)
            let serverClient = try await replicaClient("mac", of: host)
            let mac = HostBacklogStorage(client: macClient, delay: .zero)
            let server = HostBacklogStorage(client: serverClient, delay: .zero)
            let sync = ReplicaSync(.backlog)
            let hub = ReplicaPeer(client: macClient, project: Self.onMac)
            let spokes = [ReplicaPeer(client: serverClient, project: Self.onServer)]

            try await Self.change(mac, Self.onMac) { backlog in
                try backlog.add(title: "One", at: Self.created)
                try backlog.add(title: "Two", at: Self.created)
            }
            #expect(Self.noFailures(try await sync.run(hub: hub, spokes: spokes)))
            #expect(await server.load(project: Self.onServer) == (await mac.load(project: Self.onMac)))

            // Apart, each machine changes another field of one task: both changes stay.
            try await Self.change(mac, Self.onMac) { try $0.edit(1, title: "One, on the Mac", body: "") }
            try await Self.change(server, Self.onServer) { try $0.setLabel(.bug, of: 1) }
            #expect(Self.noFailures(try await sync.run(hub: hub, spokes: spokes)))
            let together = try #require(await mac.load(project: Self.onMac))
            #expect(together.task(1)?.title == "One, on the Mac")
            #expect(together.task(1)?.label == .bug)
            #expect(await server.load(project: Self.onServer) == together)

            // One field, changed on the server after it had the Mac's change: the server's is the later.
            try await Self.change(mac, Self.onMac) { try $0.edit(2, title: "Two, on the Mac", body: "") }
            #expect(Self.noFailures(try await sync.run(hub: hub, spokes: spokes)))
            try await Self.change(server, Self.onServer) { try $0.edit(2, title: "Two, on the server", body: "") }
            #expect(Self.noFailures(try await sync.run(hub: hub, spokes: spokes)))
            #expect(await mac.load(project: Self.onMac)?.task(2)?.title == "Two, on the server")
            #expect(await server.load(project: Self.onServer)?.task(2)?.title == "Two, on the server")

            // Applying the same changes again changes nothing.
            let changes = try await sync.changes(of: hub, since: ReplicaPosition())
            let position = try await sync.apply(changes, to: spokes[0])
            #expect(position == (try await sync.position(of: spokes[0])))
            #expect(await server.load(project: Self.onServer) == (await mac.load(project: Self.onMac)))
            Self.keepRunning(macHost)
        }
    }

    @Test(arguments: HostKind.allCases)
    func aMachineAwayCatchesUpOnItsNextSync(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let macHost = InProcessHost()
            let other = InProcessHost()
            let macClient = try await replicaClient("mac", of: macHost)
            let otherClient = try await replicaClient("mac", of: other)
            var serverClient = try await replicaClient("mac", of: host)
            let sync = ReplicaSync(.backlog)
            let hub = ReplicaPeer(client: macClient, project: Self.onMac)
            let otherPeer = ReplicaPeer(client: otherClient, project: "/home/me/sundial")
            let mac = HostBacklogStorage(client: macClient, delay: .zero)
            try await Self.change(mac, Self.onMac) { try $0.add(title: "One", at: Self.created) }
            let spokes = { [ReplicaPeer(client: serverClient, project: Self.onServer), otherPeer] }
            #expect(Self.noFailures(try await sync.run(hub: hub, spokes: spokes())))

            // The Mac loses the server; the other machine changes a field, an agent on the server another.
            await serverClient.disconnect()
            try await Self.change(HostBacklogStorage(client: otherClient, delay: .zero), "/home/me/sundial") {
                try $0.edit(1, title: "One, from the other machine", body: "")
            }
            let agent = HostBacklogStorage(client: try await replicaClient("agent", of: host), delay: .zero)
            try await Self.change(agent, Self.onServer) { try $0.add(title: "Added on the server", at: Self.created) }
            let away = try await sync.run(hub: hub, spokes: spokes())
            #expect(away[0] != nil)
            #expect(away[1] == nil)

            // The Mac reaches the server again: the server gets the other machine's change, the others its own.
            serverClient = try await replicaClient("mac", of: host)
            #expect(Self.noFailures(try await sync.run(hub: hub, spokes: spokes())))
            #expect(Self.noFailures(try await sync.run(hub: hub, spokes: spokes())))
            let onMac = try #require(await mac.load(project: Self.onMac))
            #expect(onMac.tasks.map(\.title) == ["Added on the server", "One, from the other machine"])
            #expect(await agent.load(project: Self.onServer) == onMac)
            #expect(
                await HostBacklogStorage(client: otherClient, delay: .zero).load(project: "/home/me/sundial") == onMac
            )
            Self.keepRunning(macHost, other)
        }
    }

    @Test(arguments: HostKind.allCases)
    func sharedSettingsReachTheOtherMachineAndItsOwnStay(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let macHost = InProcessHost()
            let macClient = try await replicaClient("mac", of: macHost)
            let serverClient = try await replicaClient("mac", of: host)
            let mac = HostProjectPreferences(client: macClient, delay: .zero)
            let server = HostProjectPreferences(client: serverClient, delay: .zero)
            let macRoot = URL(filePath: Self.onMac, directoryHint: .isDirectory)
            let serverRoot = URL(filePath: Self.onServer, directoryHint: .isDirectory)
            let sync = ReplicaSync(.sharedPreferences)
            let hub = ReplicaPeer(client: macClient, project: Self.onMac)
            let spokes = [ReplicaPeer(client: serverClient, project: Self.onServer)]

            var onMac = ProjectPreferences(root: macRoot)
            onMac.favouriteBranches = ["refs/heads/main"]
            onMac.lastBranchType = "fix"
            onMac.setupCommand = "make setup"
            mac.keep(onMac, previous: ProjectPreferences(root: macRoot))
            await mac.flush()
            var onServer = ProjectPreferences(root: serverRoot)
            onServer.favouriteBranches = ["refs/heads/dev"]
            onServer.setupCommand = "make server-setup"
            server.keep(onServer, previous: ProjectPreferences(root: serverRoot))
            await server.flush()

            #expect(Self.noFailures(try await sync.run(hub: hub, spokes: spokes)))
            let serverEntry = try #require(await server.load()?.first)
            #expect(serverEntry.favouriteBranches == ["refs/heads/dev", "refs/heads/main"])
            #expect(serverEntry.lastBranchType == "fix")
            #expect(serverEntry.setupCommand == "make server-setup")
            let macEntry = try #require(await mac.load()?.first)
            #expect(macEntry.favouriteBranches == ["refs/heads/dev", "refs/heads/main"])
            #expect(macEntry.setupCommand == "make setup")

            // A star taken off on the server goes off on the Mac.
            var unstarred = serverEntry
            unstarred.favouriteBranches = ["refs/heads/dev"]
            server.keep(unstarred, previous: serverEntry)
            await server.flush()
            #expect(Self.noFailures(try await sync.run(hub: hub, spokes: spokes)))
            #expect(await mac.load()?.first?.favouriteBranches == ["refs/heads/dev"])

            // A change on the server while the Mac's change comes to it: both stay, on both.
            let macBefore = try #require(await mac.load()?.first)
            var starred = macBefore
            starred.favouriteSessions = ["s1"]
            mac.keep(starred, previous: macBefore)
            await mac.flush()
            let serverBefore = try #require(await server.load()?.first)
            var flowed = serverBefore
            flowed.flow = "review"
            server.keep(flowed, previous: serverBefore)
            async let kept: Void = server.flush()
            async let synced = sync.run(hub: hub, spokes: spokes)
            _ = await kept
            _ = try await synced
            #expect(Self.noFailures(try await sync.run(hub: hub, spokes: spokes)))
            for entry in [try #require(await mac.load()?.first), try #require(await server.load()?.first)] {
                #expect(entry.flow == "review")
                #expect(entry.favouriteSessions == ["s1"])
            }
            Self.keepRunning(macHost)
        }
    }

    @Test func threeMachinesComeTogetherThroughTheMac() async throws {
        let names = LinuxMachines.names
        let first = HostKind.linuxStdio(names[0])
        let second = HostKind.linuxStdio(names[names.count > 1 ? 1 : 0])
        try await first.withFreshHost { one, _ in
            try await second.withFreshHost { two, _ in
                let macHost = InProcessHost()
                let macClient = try await replicaClient("mac", of: macHost)
                let oneClient = try await replicaClient("mac", of: one)
                let twoClient = try await replicaClient("mac", of: two)
                let sync = ReplicaSync(.backlog)
                let hub = ReplicaPeer(client: macClient, project: Self.onMac)
                let spokes = [
                    ReplicaPeer(client: oneClient, project: "/srv/one/sundial"),
                    ReplicaPeer(client: twoClient, project: "/srv/two/sundial"),
                ]
                let mac = HostBacklogStorage(client: macClient, delay: .zero)
                let onOne = HostBacklogStorage(client: oneClient, delay: .zero)
                let onTwo = HostBacklogStorage(client: twoClient, delay: .zero)

                try await Self.change(mac, Self.onMac) { try $0.add(title: "From the Mac", at: Self.created) }
                #expect(Self.noFailures(try await sync.run(hub: hub, spokes: spokes)))
                // Each machine changes the task and adds one of its own, apart: the numbers they took clash.
                try await Self.change(onOne, "/srv/one/sundial") { backlog in
                    try backlog.setLabel(.feature, of: 1)
                    try backlog.add(title: "From one", at: Self.created)
                }
                try await Self.change(onTwo, "/srv/two/sundial") { backlog in
                    try backlog.move(1, to: .done, listed: { _ in false }, at: Self.created)
                    try backlog.add(title: "From two", at: Self.created)
                }
                try await Self.change(mac, Self.onMac) { try $0.edit(1, title: "Edited on the Mac", body: "") }
                #expect(Self.noFailures(try await sync.run(hub: hub, spokes: spokes)))
                #expect(Self.noFailures(try await sync.run(hub: hub, spokes: spokes)))

                let together = try #require(await mac.load(project: Self.onMac))
                #expect(await onOne.load(project: "/srv/one/sundial") == together)
                #expect(await onTwo.load(project: "/srv/two/sundial") == together)
                #expect(together.task(1)?.title == "Edited on the Mac")
                #expect(together.task(1)?.label == .feature)
                #expect(together.task(1)?.status == .done)
                #expect(Set(together.tasks.map(\.title)) == ["Edited on the Mac", "From one", "From two"])
                #expect(Set(together.tasks.map(\.number)) == [1, 2, 3])
                #expect(together.nextNumber == 4)
                Self.keepRunning(macHost)
            }
        }
    }
}
