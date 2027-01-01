import DrakkarHost
import DrakkarLink
import DrakkarLinkDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHostDarwin
@testable import DrakkarRemote

private let isLive = ProcessInfo.processInfo.environment["DRAKKAR_LIVE_RELAY"] != nil

extension HostInstallIntegrationTests {
    private static let macs = "~/.drakkar-host/machines/*/devices/trusted-macs.json"

    private struct Mac {
        let engine: HostEngine
        let window: HostClient

        init(relay: any RelayNetwork, address: RelayAddress) async throws {
            let missing = FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID().uuidString)")
            let keys = FakeDeviceKeys()
            var links = DeviceLinkSeams()
            links.address = address
            engine = HostEngine.userMacForTests(
                identity: HostEngine.Identity(hostId: HostID(rawValue: "mac"), build: "test"),
                platform: MacOverRelay(relay: relay),
                storage: .inMemory,
                adapters: AgentUnderTest.claude.adapters(
                    claude: ClaudeFolders(root: missing),
                    registry: AgentRegistry([])
                ),
                devices: DeviceParts(
                    own: OwnDevices(keys: keys, machine: keys.machine, machineName: { "Mac" }),
                    proxy: { nil }
                ),
                seams: HostEngine.TestSeams(liveSessions: { AsyncStream { _ in } }, devices: links)
            )
            window = DeviceStand.client()
            try await window.connect(over: await engine.connectInMemory())
        }

        func call<Answer: Codable & Sendable>(_ call: DeviceCall, as _: Answer.Type = DevicesState.self) async throws
            -> Answer
        {
            try await window.call(RPCMethod(call.method, changesState: call.changesState), call)
        }

        func pair(_ phone: PhoneStandIn) async throws -> (link: String, mac: PairedMac) {
            let link = try await call(.begin, as: DeviceCode.self).link.revealed
            async let answer = phone.pair(with: link)
            let request = try #require(
                await eventuallyRead(looks: 4000) { () -> UUID? in
                    guard case .asking(let request, phone.code, _, _, _) = try await call(.list).pairing else {
                        return nil
                    }
                    return request
                }
            )
            _ = try await call(.connect(request: request))
            return (link, try await answer.get())
        }
    }

    private struct MacOverRelay: HostPlatform {
        let relay: any RelayNetwork
        let system = HostSystem(os: "test", arch: "test")
        let log = DrakkarLog.silent
        let processes: any ProcessRunner = TestProcesses()
        let watcher: (any FolderWatcher)? = nil

        func trash(_ item: URL) throws {
            throw CocoaError(.featureUnsupported)
        }
    }

    private struct Online {
        let server: InstallServer
        let link: SSHConnection
        let remote: RemoteHostClient
        let hostId: HostID
        let build: String

        func command(_ owner: String, forgetting: Bool = false) async throws -> RemoteRun {
            let command = try RemoteCommand.hostDevices(build: build, owner: owner, forgetting: forgetting)
            return try await link.run(command, input: [], limit: .seconds(30))
        }

        func keys(for owner: String) async throws -> ServerDeviceKeys {
            let run = try await command(owner)
            #expect(run.status == 0, "\(run.errors)")
            return try JSONDecoder().decode(ServerDeviceKeys.self, from: Data(run.output.utf8))
        }

        func prove(_ mac: Mac) async throws {
            let calls = HostServerDevices(client: remote.client)
            let given = try await calls.challenge()
            let claim = DeviceWindowClaim(
                hostId: hostId,
                run: try #require(await remote.client.run),
                connection: given.connection,
                challenge: given.challenge
            )
            let signed = try await mac.call(.proveWindow(claim), as: DeviceSignature.self)
            let owner = try #require(try await mac.call(.list).delivery?.owner)
            try await calls.prove(owner: owner, signature: signed.signature)
        }

        func sync(_ mac: Mac) async throws -> [String] {
            let trust = try await mac.call(.trust(server: hostId.rawValue), as: DeviceTrust.self)
            return try await HostServerDevices(client: remote.client).sync(trust).devices
        }

        func stop() async {
            await remote.stop()
            await server.stop()
        }
    }

    private func installed(reachesTheRelay: Bool) async throws -> Online {
        let server = try await fixture.server()
        let build = fixture.current.build
        if !reachesTheRelay {
            let nowhere = AgentProxy(address: "http://127.0.0.1:9")
            let proxy = try #require(String(bytes: try JSONEncoder().encode(nowhere), encoding: .utf8))
            let folder = "~/.drakkar-host/secrets"
            _ = try await server.run(
                "umask 077; mkdir -p \(folder); printf %s '\(proxy)' > \(folder)/claude-proxy.json"
            )
        }
        let link = try link(to: server, build: build)
        let installer = HostInstaller(shell: link, binaries: fixture.current)
        let remote = remote(link, installer: installer, build: build)
        await remote.start()
        #expect(await online(remote) == build)
        guard case .online(let result) = await remote.status else { throw CancellationError() }
        return Online(server: server, link: link, remote: remote, hostId: result.hostId, build: build)
    }

    @Test(HangGuard(looks: 900))
    func windowProvesItselfToARealHostAndGivesItsDevices() async throws {
        let network = FakeRelayNetwork()
        let address = RelayAddress(host: FakeRelay.address)
        let mac = try await Mac(relay: network, address: address)
        let phone = try PhoneStandIn { try await network.open(address, room: $0, through: nil) }
        let paired = try await mac.pair(phone)
        let host = try await installed(reachesTheRelay: false)
        let calls = HostServerDevices(client: host.remote.client)
        let owner = paired.mac.owner.hex

        #expect(try await host.command(owner.uppercased()).status == 64)
        let keys = try await host.keys(for: owner)
        #expect(try await host.keys(for: owner) == keys)
        let modes = "stat -c '%a %F' ~/.drakkar-host/machines/*/devices ~/.drakkar-host/machines/*/devices/*"
        #expect(
            try await host.server.run(modes).split(separator: "\n") == [
                "700 directory", "600 regular file", "600 regular empty file", "600 regular file",
            ]
        )

        let server = DeviceServer(id: host.hostId.rawValue, name: "box", link: keys.link, relay: keys.relay)
        _ = try await mac.call(.setServers([server]))
        await #expect(throws: HostError.unauthorized) { try await host.sync(mac) }
        await #expect(throws: HostError.unauthorized) {
            _ = try await calls.challenge()
            try await calls.prove(owner: owner, signature: String(repeating: "00", count: 64))
        }
        try await host.prove(mac)
        let kept = try await host.sync(mac)
        #expect(kept == [phone.keys(with: paired.mac).room(SwiftCryptography()).hex])
        #expect(try await host.server.run("cat \(Self.macs)").contains(phone.identity.publicKeys.relay.hex))

        let run = await host.remote.client.run
        let restart = try await host.link.run(
            try RemoteCommand.hostRestart(build: host.build),
            input: [],
            limit: .seconds(30)
        )
        #expect(restart.status == 0)
        #expect(
            await eventually(looks: 600, every: .milliseconds(100)) {
                guard case .online = await host.remote.status else { return false }
                return await host.remote.client.run != run
            }
        )
        await #expect(throws: HostError.unauthorized) { try await host.sync(mac) }
        #expect(try await host.keys(for: owner) == keys)
        #expect(try await host.server.run("cat \(Self.macs)").contains(phone.identity.publicKeys.relay.hex))
        try await host.prove(mac)
        #expect(try await host.sync(mac) == kept)

        #expect(try await host.command(owner, forgetting: true) == RemoteRun(status: 0, output: "", errors: ""))
        // A window that is proven gets no challenge: this one is a new connection.
        #expect(await eventually(looks: 600, every: .milliseconds(100)) { (try? await calls.challenge()) != nil })
        await #expect(throws: HostError.unauthorized) { try await host.sync(mac) }
        await #expect(throws: HostError.unauthorized) { try await host.prove(mac) }
        #expect(try await !host.server.run("cat \(Self.macs)").contains(phone.identity.publicKeys.relay.hex))
        await host.stop()
        await mac.engine.stop()
    }

    /// Off unless asked, as `LivePairingTests`; the device closes its room at the end.
    @Test(.enabled(if: isLive), HangGuard(looks: 900))
    func deviceReachesARealHostOverTheRealRelayWithoutTheMac() async throws {
        let mac = try await Mac(relay: DarwinRelayNetwork(networkChanges: { AsyncStream { _ in } }), address: .drakkar)
        let phone = try PhoneStandIn(address: RelayAddress.drakkar.host) {
            try await URLSessionRelaySocket.open(.drakkar, room: $0)
        }
        let host = try await installed(reachesTheRelay: true)
        let paired = try await mac.pair(phone)
        var failure: (any Error)?
        do { try await reach(host, of: mac, from: phone, paired.mac) } catch { failure = error }
        await mac.engine.stop()
        let room = phone.keys(with: paired.mac).room(SwiftCryptography())
        let connection = try await phone.enter(paired.mac)
        await connection.ask(try .close(room, phone: phone.identity.relay, cryptography: SwiftCryptography()))
        #expect(await connection.ended() == .refused(.closed))
        tell("the room is closed")
        #expect(
            await eventually(looks: 300, every: .milliseconds(100)) {
                try await !host.server.run("cat \(Self.macs)").contains(phone.identity.publicKeys.relay.hex)
            }
        )
        tell("the server removed the pair by itself")
        await host.stop()
        if let failure { throw failure }
    }

    private func reach(_ host: Online, of mac: Mac, from phone: PhoneStandIn, _ given: PairedMac) async throws {
        let keys = try await host.keys(for: given.owner.hex)
        try await host.prove(mac)
        let server = DeviceServer(id: host.hostId.rawValue, name: "box", link: keys.link, relay: keys.relay)
        _ = try await mac.call(.setServers([server]))
        _ = try await host.sync(mac)
        #expect(
            await eventually(looks: 300, every: .milliseconds(100)) {
                try await mac.call(.list).delivery?.servers.first?.rooms.count == 1
            }
        )
        let start = ContinuousClock.now
        _ = try await host.sync(mac)
        await mac.engine.stop()
        let peer = LinkPeer(
            link: try #require(AgreementPublicKey(hex: keys.link)),
            relay: try #require(SigningPublicKey(hex: keys.relay))
        )
        let connection = try await phone.enter(given)
        let client = DeviceStand.client()
        let transport = try #require(
            await eventuallyRead(looks: 200, every: .milliseconds(100)) { try? await connection.openChannel(to: peer) }
        )
        try await client.connect(over: transport)
        _ = try await HostPower(client: client).status()
        tell("the device got an answer of the server, the Mac stopped, after \(ContinuousClock.now - start)")
        await #expect(throws: HostError.unauthorized) { _ = try await client.call(.hostCheck, Empty()) }
        await connection.close()
    }

    private func tell(_ what: String) {
        FileHandle.standardError.write(Data("live server: \(what)\n".utf8))
    }
}
