import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A server's host in this process that keeps a copy of the Mac's connections, as a server's daemon does.
@MainActor
struct SyncServer {
    let name: String
    let client: HostClient
    let hostId: HostID
    private let host: LocalHost

    struct Link: ServerLink {
        let client: HostClient
        func start() async {}
        func reconnectNow() async {}
        func stop() async {}
    }

    /// Adds a server named `name` to `machines`, its client connected; it answers once ``answer(_:)`` says so.
    ///
    /// - Parameters:
    ///   - machines: The machines.
    ///   - name: Its name.
    ///   - syncs: Whether the user agreed to sync connections to it.
    ///   - log: Keeps the calls its client sends, and has the host refuse some.
    /// - Throws: `HostError` when its client does not connect.
    init(
        adding machines: MachineStore,
        named name: String = "dev-1",
        syncs: Bool = true,
        log: HostCallLog? = nil
    ) async throws {
        self.name = name
        host = LocalHost.inProcess(connections: ConnectionStore(folder: nil, log: DrakkarLog.silent))
        client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        let transport = await host.connect()
        let result = try await client.connect(over: log?.wrap(transport) ?? transport)
        hostId = result.hostId
        var saved = SavedServer(name: name, address: "dev@\(name)", syncConnections: syncs, setupFinished: true)
        saved.hostId = result.hostId.rawValue
        machines.add(saved, link: Link(client: client))
    }

    /// Tells `machines` that the server's host answers.
    func answer(_ machines: MachineStore) {
        machines.noteReached(name, ServerReach(hostId: hostId, home: URL(filePath: "/home/dev")))
    }

    /// The connections the host keeps.
    func kept() async throws -> [SyncedConnection] {
        try await HostConnections(client: client).list()
    }

    /// The secrets the host keeps, by key, with their stamps.
    func secrets() async throws -> [SecretKey: String] {
        Dictionary(uniqueKeysWithValues: try await HostConnections(client: client).secrets().map { ($0.key, $0.stamp) })
    }

    /// Whether the host keeps exactly `values`.
    func holds(_ values: [SecretKey: String]) async throws -> Bool {
        let stamps = try await secrets()
        return stamps.count == values.count
            && values.allSatisfy { key, value in stamps[key].map { SecretStamp.matches($0, value) } ?? false }
    }
}

/// The allowed connections a test gives the runner, counting its reads and holding the next one when asked.
final class FakeConnectionsSource: ConnectionsSourceReading {
    private struct State {
        var allowed = AllowedConnections()
        var failure: ConnectionsSourceError?
        var reads: [Bool] = []
    }

    private let state = Mutex(State())
    let hold = FakeHold()

    var allowed: AllowedConnections {
        get { state.withLock { $0.allowed } }
        set { state.withLock { $0.allowed = newValue } }
    }

    var failure: ConnectionsSourceError? {
        get { state.withLock { $0.failure } }
        set { state.withLock { $0.failure = newValue } }
    }

    /// Whether Keychain could ask the user, read by read.
    var reads: [Bool] { state.withLock { $0.reads } }

    func read(asking: Bool) async throws(ConnectionsSourceError) -> AllowedConnections {
        state.withLock { $0.reads.append(asking) }
        await hold.pass()
        let (allowed, failure) = state.withLock { ($0.allowed, $0.failure) }
        if let failure { throw failure }
        return allowed
    }
}

/// The copies of the connections on servers: what a server gets, when, and what it keeps when its sync is off.
@MainActor
@Suite(.hangGuard)
struct ConnectionsSyncRunnerTests {
    private let machines = MachineStore(thisMac: LocalHost.inProcess())
    private let events = MachineEvents()
    private let told = ConnectionsSyncEvents()
    private let source = FakeConnectionsSource()

    private static let logs = SyncedConnection(
        name: "logs",
        definition: .object(["name": "logs", "kind": "mcp", "server": .object(["command": "logs-server"])])
    )
    private static let landing = SyncedConnection(
        name: "primrose.landing",
        definition: .object(["name": "primrose.landing", "kind": "secret"]),
        binding: ConnectionBinding(projects: ["/Users/me/Projects/primrose"])
    )
    private static let token = SecretKey(connection: "logs", name: "LOGS_TOKEN")
    private static let stripe = SecretKey(connection: "primrose.landing", name: "landing")

    /// A runner over the test's machines and source that waits `debounce` after a change.
    private func runner(debounce: Duration = .milliseconds(20), activities: ActivityCenter? = nil)
        -> ConnectionsSyncRunner
    {
        let runner = ConnectionsSyncRunner(
            machines: machines,
            source: source,
            activities: activities,
            debounce: debounce
        )
        follow(runner)
        events.syncConnections = { [weak runner] name in runner?.consentChanged(name) }
        return runner
    }

    /// Hands `runner` the machines' changes of reach and the test's places.
    private func follow(_ runner: ConnectionsSyncRunner) {
        events.reach = { [weak runner] in runner?.reachChanged() }
        machines.delegate = events
        runner.delegate = told
        runner.outcomeDelegate = told
    }

    @Test func aServerThatAnswersGetsTheAllowedConnectionsTheirValuesAndItsPlacesRoots() async throws {
        source.allowed = AllowedConnections(
            connections: [Self.logs, Self.landing],
            secrets: [Self.token: "token-1", Self.stripe: "sk_live_1"]
        )
        let server = try await SyncServer(adding: machines)
        let runner = runner()
        told.placeRoot = { root, host in
            root == "/Users/me/Projects/primrose" && host == server.hostId ? "/home/dev/primrose" : nil
        }
        runner.start()
        // Not answering: nothing to bring yet.
        #expect(runner.isIdle)

        server.answer(machines)
        #expect(await eventually { runner.outcomes[server.name] == .synced(2) })
        var landing = Self.landing
        landing.binding = ConnectionBinding(projects: ["/home/dev/primrose"])
        #expect(try await server.kept().sorted { $0.name < $1.name } == [Self.logs, landing])
        #expect(try await server.holds([Self.token: "token-1", Self.stripe: "sk_live_1"]))
        #expect(source.reads == [false])
    }

    @Test func aConnectionOfAllProjectsGoesToAServerWithoutAPlaceOfAnyForEveryProjectThere() async throws {
        var landing = Self.landing
        landing.binding.allProjects = true
        source.allowed = AllowedConnections(connections: [landing], secrets: [Self.stripe: "sk_live_1"])
        let server = try await SyncServer(adding: machines)
        let runner = runner()
        runner.start()
        server.answer(machines)
        #expect(await eventually { runner.outcomes[server.name] == .synced(1) })
        landing.binding = ConnectionBinding(allProjects: true)
        #expect(try await server.kept() == [landing])
    }

    @Test func anSSHConnectionGoesWithThisServersKeyPathAloneAndNothingOfTheMacsKey() async throws {
        let server = try await SyncServer(adding: machines)
        let other = "6f1c0b7e-another-server"
        let definition: JSONValue = .object([
            "name": "prod-logs", "kind": "ssh", "host": "logs.example.com", "port": 22, "user": "deploy",
            "key_file": "/Users/me/.ssh/prod_ed25519",
            "machine_keys": .object([server.hostId.rawValue: "~/.ssh/prod_ed25519", other: "~/keys/prod"]),
        ])
        var ssh = SyncedConnection(name: "prod-logs", definition: definition)
        ssh.knownHosts = ["logs.example.com ssh-ed25519 AAAAC3Nza"]
        source.allowed = AllowedConnections(connections: [ssh])
        let runner = runner()
        runner.start()
        server.answer(machines)
        #expect(await eventually { runner.outcomes[server.name] == .synced(1) })
        let kept = try #require(try await server.kept().first)
        #expect(kept.keyPath == "~/.ssh/prod_ed25519")
        #expect(kept.machine == server.name)
        #expect(kept.knownHosts == ssh.knownHosts)
        // Neither the Mac's key file nor another server's path goes there.
        #expect(kept.definition["key_file"] == nil && kept.definition["machine_keys"] == nil)
        let sent = String(bytes: try JSONEncoder().encode(kept), encoding: .utf8) ?? ""
        #expect(!sent.contains("~/keys/prod") && !sent.contains("/Users/me/.ssh"))
        #expect(try await server.secrets().isEmpty)

        // A server with no path of its own gets the connection without one: its runs say why they don't start.
        let alone = ssh.forMachine(other + "-not", named: "dev-3")
        #expect(alone.keyPath == nil && alone.machine == "dev-3")
    }

    @Test func aConnectionOfAProjectWithoutAPlaceThereStaysOffItWithItsValues() async throws {
        source.allowed = AllowedConnections(
            connections: [Self.logs, Self.landing],
            secrets: [Self.token: "token-1", Self.stripe: "sk_live_1"]
        )
        let server = try await SyncServer(adding: machines)
        let runner = runner()
        runner.start()
        server.answer(machines)
        #expect(await eventually { runner.outcomes[server.name] == .synced(1) })
        #expect(try await server.kept() == [Self.logs])
        #expect(try await server.holds([Self.token: "token-1"]))
        // Settings › Connections says it is not there, and whose it is.
        #expect(
            runner.leftOut[server.name]
                == [LeftOutConnection(connection: Self.landing.name, project: "/Users/me/Projects/primrose")]
        )

        // The project gets a place there: the connection follows, bound to it.
        told.placeRoot = { _, _ in "/srv/primrose" }
        runner.placesChanged(on: server.hostId)
        #expect(await eventually { runner.outcomes[server.name] == .synced(2) })
        #expect(runner.leftOut[server.name] == nil)
        let bound = ConnectionBinding(projects: ["/srv/primrose"])
        let kept = try await server.kept()
        #expect(kept.contains { $0.name == Self.landing.name && $0.binding == bound })
        #expect(try await server.holds([Self.token: "token-1", Self.stripe: "sk_live_1"]))
    }

    @Test func turningSyncOffErasesTheCopyAndOnBringsItBack() async throws {
        source.allowed = AllowedConnections(connections: [Self.logs], secrets: [Self.token: "token-1"])
        let server = try await SyncServer(adding: machines)
        let runner = runner()
        runner.start()
        server.answer(machines)
        #expect(await eventually { runner.outcomes[server.name] == .synced(1) })

        machines.update(server.name) { $0.syncConnections = false }
        #expect(await eventually { runner.outcomes[server.name] == .synced(0) })
        #expect(try await server.kept().isEmpty)
        #expect(try await server.secrets().isEmpty)
        // Changes no longer reach it.
        #expect(await eventually { runner.isIdle })
        runner.connectionsChanged()
        #expect(runner.isIdle)

        machines.update(server.name) { $0.syncConnections = true }
        #expect(await eventually { runner.outcomes[server.name] == .synced(1) })
        #expect(try await server.holds([Self.token: "token-1"]))
    }

    @Test func aServerAwayWhenSyncWentOffIsErasedWhenItAnswers() async throws {
        source.allowed = AllowedConnections(connections: [Self.logs], secrets: [Self.token: "token-1"])
        let server = try await SyncServer(adding: machines)
        let runner = runner()
        runner.start()
        server.answer(machines)
        #expect(await eventually { runner.outcomes[server.name] == .synced(1) })

        machines.noteUnreached(server.name)
        machines.update(server.name) { $0.syncConnections = false }
        // Removed and changed while away: the connection that went comes off when it answers.
        source.allowed = AllowedConnections()
        #expect(await eventually { runner.isIdle })
        #expect(try await server.kept() == [Self.logs])

        server.answer(machines)
        #expect(await eventually { try await server.kept().isEmpty })
        #expect(try await server.secrets().isEmpty)
    }

    @Test func oneSyncAtATimeAndChangesDuringItMakeOneMore() async throws {
        source.allowed = AllowedConnections(connections: [Self.logs])
        let server = try await SyncServer(adding: machines)
        let runner = runner()
        runner.start()
        source.hold.holdNext()
        server.answer(machines)
        #expect(await eventually { source.hold.isHolding })

        source.allowed = AllowedConnections(connections: [Self.logs, Self.landing.unbound])
        for _ in 0..<3 { runner.connectionsChanged() }
        #expect(source.reads.count == 1)

        source.hold.release()
        #expect(await eventually { runner.outcomes[server.name] == .synced(2) && runner.isIdle })
        #expect(source.reads.count == 2)
    }

    @Test func changesCloseTogetherGoAsOne() async throws {
        let server = try await SyncServer(adding: machines)
        let gate = DebounceGate()
        let runner = ConnectionsSyncRunner(
            machines: machines,
            source: source,
            activities: nil,
            debounce: .seconds(1),
            wait: { _ in await gate.pass() }
        )
        follow(runner)
        runner.start()
        server.answer(machines)
        gate.open()
        #expect(await eventually { runner.outcomes[server.name] == .synced(0) && runner.isIdle })

        gate.close()
        source.allowed = AllowedConnections(connections: [Self.logs])
        for _ in 0..<5 { runner.connectionsChanged() }
        #expect(source.reads.count == 1)
        gate.open()
        #expect(await eventually { runner.outcomes[server.name] == .synced(1) && runner.isIdle })
        #expect(source.reads.count == 2)
    }

    @Test func consentTakenBackDuringTheReadSendsNoValue() async throws {
        source.allowed = AllowedConnections(connections: [Self.logs], secrets: [Self.token: "token-1"])
        let server = try await SyncServer(adding: machines)
        let runner = runner()
        let seen = SeenOutcomes()
        told.changed = { [weak runner] in seen.outcomes.append(runner?.outcomes[server.name]) }
        runner.start()
        source.hold.holdNext()
        server.answer(machines)
        #expect(await eventually { source.hold.isHolding })

        machines.update(server.name) { $0.syncConnections = false }
        source.hold.release()
        #expect(await eventually { runner.outcomes[server.name] == .synced(0) && runner.isIdle })
        // The sync that read the values ended without sending them: the one after erased nothing but kept none.
        #expect(seen.outcomes == [.synced(0)])
        #expect(try await server.kept().isEmpty)
        #expect(try await server.secrets().isEmpty)
        #expect(source.reads.count == 1)
    }

    @Test func aFailedReadIsTheServersFailureAndRetryMayAskKeychain() async throws {
        source.failure = .keychain(.refusedByUser)
        let server = try await SyncServer(adding: machines)
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let runner = ConnectionsSyncRunner(
            machines: machines,
            source: source,
            activities: nil,
            debounce: .zero,
            now: { at }
        )
        follow(runner)
        runner.start()
        server.answer(machines)
        #expect(
            await eventually {
                runner.outcomes[server.name] == .failed(.source(.keychain(.refusedByUser)), at: at)
            }
        )
        #expect(source.reads == [false])

        source.failure = nil
        source.allowed = AllowedConnections(connections: [Self.logs])
        runner.retry(server.name)
        #expect(await eventually { runner.outcomes[server.name] == .synced(1) })
        #expect(source.reads == [false, true])
    }

    @Test func aSyncShowsAsABackgroundActivityThatEndsWhetherItWentOrFailed() async throws {
        source.allowed = AllowedConnections(connections: [Self.logs])
        let server = try await SyncServer(adding: machines)
        let activities = ActivityCenter(threshold: .zero)
        let runner = runner(activities: activities)
        source.hold.holdNext()
        runner.start()
        server.answer(machines)
        #expect(await eventually { source.hold.isHolding })
        let shown = try #require(activities.shown.first)
        #expect(shown.title == "Syncing connections to dev-1" && shown.machine == .server("dev-1"))
        #expect(shown.starter == .automatic && shown.cancel == nil && shown.afterQuit == .catchesUpOnLaunch)
        source.hold.release()
        #expect(await eventually { runner.outcomes[server.name] == .synced(1) })
        #expect(await eventually { activities.activities.isEmpty })

        source.failure = .keychain(.refusedByUser)
        runner.retry(server.name)
        #expect(
            await eventually {
                if case .failed(.source, _)? = runner.outcomes[server.name] { return true }
                return false
            }
        )
        #expect(await eventually { activities.activities.isEmpty })
    }

    @Test func aServerThatDroppedFailsWithItsHostsError() async throws {
        source.allowed = AllowedConnections(connections: [Self.logs])
        let server = try await SyncServer(adding: machines)
        let runner = runner()
        runner.start()
        await server.client.disconnect()
        // The link has not told yet: the store still holds it reached.
        server.answer(machines)
        #expect(
            await eventually {
                if case .failed(.host, _)? = runner.outcomes[server.name] { return true }
                return false
            }
        )
    }

    @Test func aServerThatStopsAnsweringEndsItsSyncAndCatchesUpWhenItAnswers() async throws {
        source.allowed = AllowedConnections(connections: [Self.logs])
        let server = try await SyncServer(adding: machines)
        let activities = ActivityCenter(threshold: .zero)
        let runner = runner(activities: activities)
        source.hold.holdNext()
        runner.start()
        server.answer(machines)
        #expect(await eventually { source.hold.isHolding })

        machines.noteUnreached(server.name)
        #expect(runner.isIdle)
        source.hold.release()
        #expect(await eventually { activities.activities.isEmpty })
        #expect(try await server.kept().isEmpty)
        #expect(runner.outcomes[server.name] == nil)

        server.answer(machines)
        #expect(await eventually { runner.outcomes[server.name] == .synced(1) })
        #expect(try await server.kept() == [Self.logs])
    }

    @Test func aRemovedServerIsForgotten() async throws {
        let server = try await SyncServer(adding: machines)
        let runner = runner()
        runner.start()
        server.answer(machines)
        #expect(await eventually { runner.outcomes[server.name] == .synced(0) })
        await machines.remove(server.name)
        #expect(runner.outcomes.isEmpty)
    }
}

/// The outcomes a runner told of, in order.
@MainActor
final class SeenOutcomes {
    var outcomes: [ConnectionsSyncOutcome?] = []
}

/// Holds the debounces of a runner until the test opens it; a cancelled one goes at once.
final class DebounceGate: Sendable {
    private let isOpen = Mutex(false)

    func open() { isOpen.withLock { $0 = true } }
    func close() { isOpen.withLock { $0 = false } }

    func pass() async {
        while !isOpen.withLock({ $0 }), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

extension SyncedConnection {
    /// The connection bound to nobody.
    var unbound: SyncedConnection {
        var connection = self
        connection.binding = .none
        return connection
    }
}
