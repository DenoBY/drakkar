import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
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

    /// Takes the server named `name` through `statuses` one after another, as its client tells them.
    private func go(_ machines: ServerMachines, _ name: String, through statuses: [RemoteHostClient.Status]) {
        var before: RemoteHostClient.Status?
        for status in statuses {
            machines.tellLink(of: name, from: before, to: status)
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
        #expect(seen.told == [.updateFailed(machine: "dev-1", reason: HostInstallFailure.noHome.words)])
    }
}
