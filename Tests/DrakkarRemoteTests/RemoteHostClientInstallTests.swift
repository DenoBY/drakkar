import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarRemote

/// An installer that installs as told.
actor FakeInstaller: HostInstalling {
    private(set) var installs = 0
    private var failures: [HostInstallFailure] = []
    private let installed: @Sendable () async -> Void

    init(installed: @escaping @Sendable () async -> Void) {
        self.installed = installed
    }

    func fail(_ failure: HostInstallFailure) {
        failures.append(failure)
    }

    func install() async throws(HostInstallFailure) {
        installs += 1
        if !failures.isEmpty { throw failures.removeFirst() }
        await installed()
    }
}

@Suite(.hangGuard)
struct RemoteHostClientInstallTests {
    let host = MemoryHost()
    let link: FakeLink
    let events = TestSystemEvents()

    init() {
        link = FakeLink(host: host)
    }

    func remote(installer: FakeInstaller?) -> RemoteHostClient {
        var configuration = RemoteHostClient.Configuration()
        configuration.backoff = Backoff(first: .milliseconds(10))
        let client = HostClient(
            identity: HostClient.Identity(
                build: "100",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        return RemoteHostClient(
            client: client,
            link: link,
            installer: installer,
            systemEvents: events,
            configuration: configuration
        )
    }

    /// No `drakkar-host` of this build: the proxy's command is not found, so the handshake gets no answer.
    func withoutHost() async {
        await host.setRefuses(true)
        await link.endWith(.commandNotFound)
    }

    @Test func missingHostIsInstalledAndThenConnects() async throws {
        await withoutHost()
        let host = host
        let installer = FakeInstaller { await host.setRefuses(false) }
        let remote = remote(installer: installer)
        var statuses = remote.statusChanges.makeAsyncIterator()
        await remote.start()
        #expect(await statuses.next() == .connecting)
        #expect(await statuses.next() == .updating)
        guard case .online(let result) = await statuses.next() else {
            Issue.record("not online")
            return
        }
        #expect(result.build == "100")
        #expect(await installer.installs == 1)
        #expect(await link.opens == 2)
        await remote.stop()
    }

    @Test func hostOfAnotherBuildIsReplaced() async throws {
        await host.setBuild("99")
        let host = host
        let installer = FakeInstaller { await host.setBuild("100") }
        let remote = remote(installer: installer)
        await remote.start()
        #expect(
            await eventually {
                if case .online(let result) = await remote.status { result.build == "100" } else { false }
            }
        )
        #expect(await installer.installs == 1)
        await remote.stop()
    }

    @Test func failedInstallTheUserFixesWaitsForThem() async throws {
        await withoutHost()
        let host = host
        let installer = FakeInstaller { await host.setRefuses(false) }
        await installer.fail(.notEnoughSpace(free: 1, needed: 2))
        let remote = remote(installer: installer)
        await remote.start()
        #expect(
            await eventually { await remote.status == .needsAttention(.install(.notEnoughSpace(free: 1, needed: 2))) }
        )
        #expect(await installer.installs == 1)
        // The user freed space: Reconnect installs.
        await link.endWith(.commandNotFound)
        await remote.reconnectNow()
        #expect(await eventually { if case .online = await remote.status { true } else { false } })
        #expect(await installer.installs == 2)
        await remote.stop()
    }

    @Test func installThatDoesNotTakeIsNotRepeated() async throws {
        await withoutHost()
        await link.endWith(.commandNotFound)
        let installer = FakeInstaller {}
        let remote = remote(installer: installer)
        await remote.start()
        #expect(await eventually { await remote.status == .needsAttention(.install(.notTakenUp)) })
        #expect(await installer.installs == 1)
        await remote.stop()
    }

    @Test func withoutAnInstallerTheMissingHostNeedsTheUser() async throws {
        await withoutHost()
        let remote = remote(installer: nil)
        await remote.start()
        #expect(await eventually { await remote.status == .needsAttention(.ssh(.commandNotFound)) })
        await remote.stop()
    }
}
