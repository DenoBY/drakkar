import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarMachineLink
@testable import DrakkarRemote

/// A server's link as the window tells it: lost once past reconnecting, back online after that, its host's update
/// failed; nothing for a link stopped on purpose.
extension ServerMachinesTests {
    private static let online = RemoteHostClient.Status.online(
        InitializeResult(
            hostId: HostID(rawValue: "server-1"),
            build: "100",
            protocolVersion: ProtocolVersion.current,
            capabilities: [],
            os: "linux",
            arch: "x86_64",
            hostTime: Timestamp(rawValue: 0),
            runId: UUID()
        )
    )

    @Test func whatAServerDoesNotTellAsItComesBackStaysAsItWasAndIsReadAgain() async throws {
        await host.tell(home: "/home/me")
        let trouble = HostNotice(
            at: Timestamp(rawValue: 1),
            kind: .machine,
            subject: "machine:git",
            trouble: .gitAccess
        )
        let position = NoticePosition(journal: Self.journal, seq: 9)
        try await host.answer(
            "notices.list",
            with: NoticesPage(
                position: position,
                complete: true,
                more: false,
                notices: [trouble],
                dismissed: [],
                summary: Self.nothing
            )
        )
        var saved = SavedServer(name: "dev-1", address: "me@dev-1", setupFinished: true)
        saved[.claude]?.signInMethod = .account
        // Waits long enough between reads again for the test to answer in between.
        let (machines, store) = machines(
            MemoryList(MachineList(client: "mac-1", servers: [saved])),
            rereads: Backoff(first: .milliseconds(300), longest: .milliseconds(300))
        )
        store.start()
        #expect(await eventually { machines.model.servers.first?.health == .attention(.noGitAccess) })
        let link = try #require(store.link(of: "dev-1") as? RemoteHostClient)
        let connects = await host.params(of: "host.initialize").count
        // Its git is looked at once what the server told on coming online is taken: once a connection.
        #expect(await eventually { await host.params(of: "gitAccess.status").count == 1 })

        await host.forget("notices.list")
        await link.client.disconnect()
        #expect(await eventually { await host.params(of: "host.initialize").count > connects })
        #expect(await eventually { await host.params(of: "gitAccess.status").count == 2 })
        #expect(machines.model.servers.first?.health == .attention(.noGitAccess))

        try await host.answer(
            "notices.list",
            with: NoticesPage(
                position: position,
                complete: true,
                more: false,
                notices: [],
                dismissed: [],
                summary: Self.nothing
            )
        )
        #expect(await eventually { machines.model.servers.first?.health == .online })
        await store.stop()
    }

    private static let nothing = NoticeSummary(events: 0, waiting: 0)

    /// Takes the server named `name` through `statuses` one after another, as its client tells them.
    private func go(_ machines: ServerMachines, _ name: String, through statuses: [RemoteHostClient.Status]) {
        var before: RemoteHostClient.Status?
        for status in statuses {
            machines.linkNews.tell(of: name, from: before, to: status)
            before = status
        }
    }

    @Test func aLinkLostIsToldOnceAndItsReturnOnce() {
        let (machines, _) = machines(MemoryList(MachineList(client: "mac-1")))
        let lost = Date()
        go(
            machines,
            "dev-1",
            through: [
                Self.online, .reconnecting(since: lost), .offline(since: lost), .offline(since: lost), Self.online,
                .reconnecting(since: lost), Self.online,
            ]
        )
        #expect(seen.told == [.linkLost(machine: "dev-1", reconnecting: true), .backOnline(machine: "dev-1")])
    }

    @Test func aServerNeverReachedOrStoppedOnPurposeTellsNothing() {
        let (machines, _) = machines(MemoryList(MachineList(client: "mac-1")))
        let lost = Date()
        go(machines, "dev-1", through: [.connecting, .offline(since: lost), .offline(since: lost)])
        go(machines, "dev-2", through: [Self.online, .offline(since: lost), .stopped, .connecting, Self.online])
        #expect(seen.told == [.linkLost(machine: "dev-2", reconnecting: true)])
    }

    @Test func aLinkWhoseSshWaitsForTheUserIsLostWithoutReconnecting() {
        let (machines, _) = machines(MemoryList(MachineList(client: "mac-1")))
        let refused = RemoteHostClient.Status.needsAttention(.ssh(.authenticationFailed))
        go(machines, "dev-1", through: [Self.online, .reconnecting(since: Date()), refused, refused, Self.online])
        #expect(seen.told == [.linkLost(machine: "dev-1", reconnecting: false), .backOnline(machine: "dev-1")])
        let words = MachineNotice.linkLost(machine: "dev-1", reconnecting: false).words
        #expect(words.detail == "Reconnect it from Machines. Agents there keep working.")
    }

    @Test func aFailedUpdateOfTheHostIsToldOnceWithWhy() {
        let (machines, _) = machines(MemoryList(MachineList(client: "mac-1")))
        let failed = RemoteHostClient.Status.needsAttention(.install(.noHome))
        go(machines, "dev-1", through: [Self.online, .updating, failed, failed])
        #expect(seen.told == [.updateFailed(machine: "dev-1", reason: HostInstallFailure.noHome.sentence)])
    }
}
