import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarRemote

/// An installer that installs as told.
actor FakeInstaller: HostInstalling {
    private(set) var installs = 0
    /// How many times the host folder was read.
    private(set) var lookups = 0
    /// Whose the host folder is.
    private var folder: InstalledHost = .unreadable
    private var failures: [HostInstallFailure] = []
    private let installed: @Sendable () async -> Void

    init(installed: @escaping @Sendable () async -> Void) {
        self.installed = installed
    }

    func fail(_ failure: HostInstallFailure) {
        failures.append(failure)
    }

    func setFolder(_ folder: InstalledHost) {
        self.folder = folder
    }

    func installedHost() async throws(HostInstallFailure) -> InstalledHost {
        lookups += 1
        return folder
    }

    func install() async throws(HostInstallFailure) {
        installs += 1
        if !failures.isEmpty { throw failures.removeFirst() }
        await installed()
        // As the real one: a cancelled upload is stopped and fails.
        if Task.isCancelled { throw .ssh(.cancelled) }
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

    func remote(installer: FakeInstaller?, expectedHost: HostID? = nil, build: String = "100") -> RemoteHostClient {
        var configuration = RemoteHostClient.Configuration()
        configuration.backoff = Backoff(first: .milliseconds(10))
        let client = HostClient(
            identity: HostClient.Identity(
                build: build,
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        return RemoteHostClient(
            client: client,
            expectedHost: expectedHost,
            link: link,
            installer: installer,
            systemEvents: events,
            configuration: configuration
        )
    }

    /// No `drakkar-host` of this build: the proxy's command is not found, so the handshake gets no answer.
    func withoutHost() async {
        await host.setAbsent(true)
        await link.endWith(.commandNotFound)
    }

    @Test func missingHostIsInstalledAndThenConnects() async throws {
        await withoutHost()
        let host = host
        let installer = FakeInstaller { await host.setAbsent(false) }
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

    static let newer = RemoteHostClient.Status.needsAttention(
        .install(.serverIsNewer(NewerServer(server: "0.13.0", mac: "0.12.1")))
    )

    @Test func aNewerHostIsKeptAndWaitsForTheUser() async throws {
        await host.setBuild("0.13.0+a")
        let host = host
        let installer = FakeInstaller { await host.setBuild("0.12.1+b") }
        let remote = remote(installer: installer, build: "0.12.1+b")
        var statuses = remote.statusChanges.makeAsyncIterator()
        await remote.start()
        #expect(await statuses.next() == .connecting)
        #expect(await statuses.next() == Self.newer)
        #expect(await remote.client.state == .disconnected)
        events.send(.networkChanged)
        #expect(await remote.attemptNow() == false)
        #expect(await remote.status == Self.newer)
        let firstConnectAndReconnect = 2
        #expect(await link.opens == firstConnectAndReconnect)
        #expect(await installer.installs == 0)
        #expect(await installer.lookups == 0)
        await remote.stop()
    }

    @Test func aNewerHostFoundBeforeTheInstallWaitsForTheUser() async throws {
        await withoutHost()
        let installer = FakeInstaller {}
        await installer.fail(.serverIsNewer(NewerServer(server: "0.13.0", mac: "0.12.1")))
        let remote = remote(installer: installer, build: "0.12.1+b")
        await remote.start()
        #expect(await eventually { await remote.status == Self.newer })
        events.send(.networkChanged)
        #expect(await link.opens == 1)
        #expect(await installer.installs == 1)
        await remote.stop()
    }

    @Test(
        arguments: [
            ("0.12.1+a", "0.13.0+b"), ("0.13.0+a", "0.13.0+b"), ("0.0.0+a", "0.12.1+b"), ("0.13.0+a", "0.0.0+b"),
        ]
    )
    func aHostNotNewerIsUpdated(server: String, mac: String) async throws {
        await host.setBuild(server)
        let host = host
        let installer = FakeInstaller { await host.setBuild(mac) }
        let remote = remote(installer: installer, build: mac)
        await remote.start()
        #expect(
            await eventually {
                if case .online(let result) = await remote.status { result.build == mac } else { false }
            }
        )
        #expect(await installer.installs == 1)
        await remote.stop()
    }

    @Test func failedInstallTheUserFixesWaitsForThem() async throws {
        await withoutHost()
        let host = host
        let installer = FakeInstaller { await host.setAbsent(false) }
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

    @Test func reconnectStopsAStuckInstallAndTriesAgainAtOnce() async throws {
        await withoutHost()
        let host = host
        let started = Shared(0)
        // The first install's upload stops moving and never ends by itself.
        let installer = FakeInstaller {
            let first = started.withLock { count in
                count += 1
                return count == 1
            }
            if first {
                try? await Task.sleep(for: .seconds(3600))
            } else {
                await host.setAbsent(false)
            }
        }
        let remote = remote(installer: installer)
        await remote.start()
        #expect(await eventually { started.withLock { $0 } == 1 })
        #expect(await remote.status == .updating)
        await link.endWith(.commandNotFound)
        await remote.reconnectNow()
        #expect(await eventually { if case .online = await remote.status { true } else { false } })
        #expect(await installer.installs == 2)
        // The attempt after the stop was the user's, so it could ask; the one after the second install was not.
        #expect(await link.interactive == [true, true, false])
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

    @Test func anotherHostsFolderGetsNothingAndReadsAsReinstalled() async throws {
        await withoutHost()
        let installer = FakeInstaller {}
        await installer.setFolder(.host(HostID(rawValue: "b96f8ed2")))
        let remote = remote(installer: installer, expectedHost: HostID(rawValue: "74dcf748"))
        var statuses = remote.statusChanges.makeAsyncIterator()
        await remote.start()
        #expect(await statuses.next() == .connecting)
        #expect(await statuses.next() == .needsAttention(.wrongHost(.init(id: HostID(rawValue: "b96f8ed2")))))
        #expect(await installer.lookups == 1)
        #expect(await installer.installs == 0)
        await remote.stop()
    }

    @Test func folderOfTheMachinesOwnHostIsUpdatedAsBefore() async throws {
        await withoutHost()
        let host = host
        let installer = FakeInstaller { await host.setAbsent(false) }
        await installer.setFolder(.host(HostID(rawValue: "server-1")))
        let remote = remote(installer: installer, expectedHost: HostID(rawValue: "server-1"))
        var statuses = remote.statusChanges.makeAsyncIterator()
        await remote.start()
        #expect(await statuses.next() == .connecting)
        #expect(await statuses.next() == .updating)
        guard case .online(let result) = await statuses.next() else {
            Issue.record("not online")
            return
        }
        #expect(result.hostId == HostID(rawValue: "server-1"))
        #expect(await installer.lookups == 1)
        #expect(await installer.installs == 1)
        await remote.stop()
    }

    @Test func aNewServerIsInstalledWithoutLookingAtItsFolder() async throws {
        await withoutHost()
        let host = host
        let installer = FakeInstaller { await host.setAbsent(false) }
        await installer.setFolder(.newID)
        let remote = remote(installer: installer)
        await remote.start()
        #expect(await eventually { if case .online = await remote.status { true } else { false } })
        #expect(await installer.lookups == 0)
        #expect(await installer.installs == 1)
        await remote.stop()
    }

    @Test func aFolderWithoutAHostIdWaitsForTheUserAndTheirHostIsInstalled() async throws {
        await withoutHost()
        let host = host
        let installer = FakeInstaller { await host.setAbsent(false) }
        await installer.setFolder(.newID)
        let remote = remote(installer: installer, expectedHost: HostID(rawValue: "74dcf748"))
        await remote.start()
        #expect(await eventually { await remote.status == .needsAttention(.wrongHost(.init(id: nil))) })
        #expect(await installer.installs == 0)
        await link.endWith(.commandNotFound)
        #expect(await remote.attemptNow() == false)
        #expect(await remote.status == .needsAttention(.wrongHost(.init(id: nil))))
        #expect(await installer.installs == 0)
        // Use this server: the first host to start there is the machine's.
        #expect(await !remote.takeHost(HostID(rawValue: "74dcf748")))
        #expect(await remote.takeHost(nil))
        await link.endWith(.commandNotFound)
        await remote.reconnectNow()
        #expect(
            await eventually {
                guard case .online(let result) = await remote.status else { return false }
                return result.hostId == HostID(rawValue: "server-1")
            }
        )
        #expect(await installer.installs == 1)
        await host.setHostId(HostID(rawValue: "someone-else"))
        await link.setHealthy(false)
        events.send(.networkChanged)
        let another = RemoteHostClient.AnotherHost(id: HostID(rawValue: "someone-else"), build: "100")
        #expect(await eventually { await remote.status == .needsAttention(.wrongHost(another)) })
        await remote.stop()
    }

    @Test func aNewServersFirstHostIsItsHost() async throws {
        let remote = remote(installer: FakeInstaller {})
        await remote.start()
        #expect(await eventually { if case .online = await remote.status { true } else { false } })
        await host.setHostId(HostID(rawValue: "someone-else"))
        await link.setHealthy(false)
        events.send(.networkChanged)
        let another = RemoteHostClient.AnotherHost(id: HostID(rawValue: "someone-else"), build: "100")
        #expect(await eventually { await remote.status == .needsAttention(.wrongHost(another)) })
        await remote.stop()
    }

    @Test func hostOfAnotherBuildThatAnsweredAsTheMachinesIsUpdatedWithoutReadingItsFolder() async throws {
        await host.setBuild("99")
        let host = host
        let installer = FakeInstaller { await host.setBuild("100") }
        await installer.setFolder(.newID)
        let remote = remote(installer: installer, expectedHost: HostID(rawValue: "server-1"))
        await remote.start()
        #expect(
            await eventually {
                if case .online(let result) = await remote.status { result.build == "100" } else { false }
            }
        )
        #expect(await installer.lookups == 0)
        #expect(await installer.installs == 1)
        await remote.stop()
    }

    @Test func hostOfAnotherBuildAndAnotherIdIsNotReplaced() async throws {
        await host.setBuild("99")
        await host.setHostId(HostID(rawValue: "b96f8ed2"))
        let installer = FakeInstaller {}
        let remote = remote(installer: installer, expectedHost: HostID(rawValue: "74dcf748"))
        await remote.start()
        let another = RemoteHostClient.AnotherHost(id: HostID(rawValue: "b96f8ed2"), build: "99")
        #expect(await eventually { await remote.status == .needsAttention(.wrongHost(another)) })
        #expect(await installer.installs == 0)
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
