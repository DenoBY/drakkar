import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarTestSupport
import DrakkarUI
import Foundation
import Synchronization
import Testing

@testable import DrakkarMachineLink

/// The sync of the connections on the screens: Settings › Connections' line, the count in Settings › Machines and
/// its Retry.
@MainActor
@Suite(.hangGuard)
struct ConnectionsSyncLinkTests {
    /// The source of a test: no connections, counting its reads.
    final class CountingSource: ConnectionsSourceReading {
        private let asked = Mutex<[Bool]>([])

        var reads: [Bool] { asked.withLock { $0 } }

        func read(asking: Bool) async throws(ConnectionsSourceError) -> AllowedConnections {
            asked.withLock { $0.append(asking) }
            return AllowedConnections()
        }
    }

    private static let at = Date(timeIntervalSince1970: 1_800_000_000)
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()

    private func server(_ name: String, syncs: Bool) -> SavedServer {
        SavedServer(name: name, address: "me@\(name)", syncConnections: syncs, setupFinished: true)
    }

    @Test func theLineListsTheServersThatSyncAndMarksTheOfflineOnes() {
        let facts = SettingsConnectionsSync.facts(
            servers: [server("dev-1", syncs: true), server("dev-2", syncs: false), server("home", syncs: true)],
            health: ["dev-1": .online, "dev-2": .online, "home": .offline(since: "14:02")],
            outcomes: ["dev-1": .synced(3)]
        )
        #expect(facts == ConnectionsSyncFacts(targets: [.init("dev-1"), .init("home", offlineSince: "14:02")]))
        #expect(facts.isShown)
        let none = SettingsConnectionsSync.facts(servers: [server("dev-2", syncs: false)], health: [:], outcomes: [:])
        #expect(!none.isShown)
    }

    @Test func aConnectionOfAProjectNotOnAServerThatSyncsGetsALineUnderIt() {
        let facts = SettingsConnectionsSync.facts(
            servers: [server("dev-1", syncs: true), server("dev-2", syncs: false), server("dev-3", syncs: true)],
            health: [:],
            outcomes: [:],
            leftOut: [
                "dev-3": [LeftOutConnection(connection: "SENTRY_DSN", project: "/Users/me/Projects/backend")],
                "dev-1": [
                    LeftOutConnection(connection: "STRIPE_KEY", project: "/Users/me/Projects/sundial"),
                    LeftOutConnection(connection: "MAPS_KEY", project: "/Users/me/Projects/sundial"),
                ],
                // Its sync is off: nothing goes there, so nothing is missing.
                "dev-2": [LeftOutConnection(connection: "X", project: "/Users/me/Projects/x")],
            ],
            projectName: { $0 == "/Users/me/Projects/sundial" ? "Sundial" : URL(filePath: $0).lastPathComponent }
        )
        #expect(
            facts.leftOut.map(\.line) == [
                "Not on dev-1: MAPS_KEY belongs to Sundial, which isn't there.",
                "Not on dev-1: STRIPE_KEY belongs to Sundial, which isn't there.",
                "Not on dev-3: SENTRY_DSN belongs to backend, which isn't there.",
            ]
        )
    }

    @Test func theLatestFailureShowsWithItsReason() {
        let earlier = Self.at.addingTimeInterval(-60)
        let facts = SettingsConnectionsSync.facts(
            servers: [server("dev-1", syncs: true), server("dev-2", syncs: true)],
            health: [:],
            outcomes: [
                "dev-1": .failed(.source(.keychain(.refusedByUser)), at: earlier),
                "dev-2": .failed(.host(.offline), at: Self.at),
            ],
            now: Self.at,
            calendar: Self.utc
        )
        #expect(facts.failure == .init(machine: "dev-2", reason: "connection dropped at 08:00"))
        let refused = SettingsConnectionsSync.reason(
            of: .host(.refused(.invalidName)),
            at: Self.at,
            now: Self.at,
            calendar: Self.utc
        )
        #expect(refused == "the server refused: invalidName")
        let unreadable = SettingsConnectionsSync.reason(
            of: .source(.unreadable(.readFailed(path: "/x", reason: "r"))),
            at: Self.at
        )
        #expect(unreadable == "Drakkar couldn't read its allowed connections")
        // Another answer of the host is said as the rest of the app says it.
        let answered = SettingsConnectionsSync.reason(of: .host(.notFound), at: Self.at)
        #expect(answered == HostError.notFound.words)
    }

    @Test func aSyncedServerShowsItsCountAndRetryReadsAgainAskingKeychain() async throws {
        let setup = try await ServerMachinesTests()
        let page = ServerMachinesTests.page(events: 0, waiting: 0, complete: true)
        try await setup.host.answer("notices.list", with: page)
        try await setup.host.answer("connection.list", with: [SyncedConnection]())
        try await setup.host.answer("connection.secret.list", with: [StoredSecret]())
        await setup.host.tell(home: "/home/me")
        var saved = server("dev-1", syncs: true)
        saved.signInMethod = "account"
        let list = ServerMachinesTests.MemoryList(MachineList(client: "mac-1", servers: [saved]))
        let (machines, store) = setup.machines(list)
        let source = CountingSource()
        let runner = ConnectionsSyncRunner(machines: store, source: source, debounce: .zero)
        machines.connectionsSync = runner
        runner.start()
        store.start()
        #expect(await eventually { store.reached["dev-1"] != nil })
        runner.reachChanged()
        #expect(await eventually { machines.model.details["dev-1"]?.sync?.synced == 0 })
        #expect(source.reads == [false])

        machines.model.perform(.retrySync("dev-1"))
        #expect(await eventually { source.reads == [false, true] })
        await store.stop()
    }
}
