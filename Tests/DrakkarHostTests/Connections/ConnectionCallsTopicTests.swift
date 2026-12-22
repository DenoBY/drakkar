import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// A server's host tells its clients how each call of a connection went: the last call of each in the snapshot of
/// `connections`, then each call its machine's journal notes, whoever noted it.
@Suite(.hangGuard)
struct ConnectionCallsTopicTests {
    @Test("A client gets the last call of each, a run's call through the journal's watch, the daemon's at once")
    func calls() async throws {
        let temp = try TempFolder()
        let folder = try temp.folder("machine")
        let journal = ConnectionCallJournal(inMachineFolder: folder, log: .silent)
        let earlier = Date(timeIntervalSince1970: 1_763_560_000)
        await journal.note("old", failure: .keyChanged, caller: "an automation", at: earlier)
        let host = InProcessHost(
            role: .server,
            connections: ConnectionStore(folder: nil, log: .silent),
            automations: AutomationMoveTests.Machine.parts(folder: folder, trash: try temp.folder("trash"))
        )
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "connection-calls-tests", name: "Connection calls tests"),
                requiresExactBuild: true
            ),
            configuration: .linuxTests
        )
        try await client.connect(over: await host.connect())
        var calls = HostConnections(client: client).calls().makeAsyncIterator()

        let known = await calls.next()
        let old = ConnectionCallNews(
            connection: "old",
            at: Timestamp(earlier),
            failure: .keyChanged,
            caller: "an automation",
            failingSince: Timestamp(earlier)
        )
        #expect(known == [old])

        // As a run's process notes it: the daemon sees it through its watch of the journal.
        await journal.note("tracker", failure: .notTrusted, caller: "an automation")
        let failed = try #require(await calls.next())
        #expect(failed.map(\.connection) == ["tracker"])
        #expect(failed.first?.failure == .notTrusted)

        // As the daemon's gateway notes it: told at once.
        await journal.note("tracker", failure: nil, caller: "claude in shop")
        await host.engine.isolated { $0.connections.tellCalls(on: $0) }
        let reached = try #require(await calls.next())
        #expect(reached.map(\.connection) == ["tracker"])
        #expect(reached.first?.failure == nil)
        #expect(reached.first?.caller == "claude in shop")
        await client.disconnect()
    }
}
