import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

struct ServerWithDevices {
    let folder: TempFolder
    let files: ServerDeviceFiles
    let network: FakeRelayNetwork
    let platform: RecordingPlatform
    let host: InProcessHost
    let pauses = HeldPausesOfLinks()

    init(
        folder: TempFolder? = nil,
        network: FakeRelayNetwork = FakeRelayNetwork(),
        agent: AgentUnderTest = .claude,
        terminals: any HostTerminals = DirectTerminals()
    ) throws {
        let folder = try folder ?? TempFolder()
        self.folder = folder
        files = ServerDeviceFiles(folder: folder.url)
        self.network = network
        platform = RecordingPlatform(terminals: terminals, relay: network)
        var seams = DeviceLinkSeams()
        seams.address = RelayAddress(host: FakeRelay.address)
        seams.random = { 1 }
        seams.pause = { [pauses] in await pauses.pause($0) }
        host = InProcessHost(
            role: .server,
            platform: platform,
            agent: agent,
            liveSessions: { AsyncStream { _ in } },
            devices: DeviceParts(trusted: files, proxy: { nil }),
            deviceSeams: seams
        )
    }

    func restarted() async throws -> ServerWithDevices {
        await host.engine.stop()
        return try ServerWithDevices(folder: folder, network: network)
    }

    @discardableResult
    func command(_ arguments: String...) async throws -> ServerDeviceKeys? {
        try await #require(ServerDevicesCommand(arguments: arguments)).run(in: files)
    }

    func window() async throws -> HostClient { try await MacWithDevices.client(of: host, as: .socket) }

    func claim(of window: HostClient, _ given: DeviceChallenge) async throws -> DeviceWindowClaim {
        DeviceWindowClaim(
            hostId: host.identity.hostId,
            run: try #require(await window.run),
            connection: given.connection,
            challenge: given.challenge
        )
    }

    func prove(_ window: HostClient, by mac: MacWithDevices) async throws {
        let server = HostServerDevices(client: window)
        let claim = try await claim(of: window, try await server.challenge())
        let signed: DeviceSignature = try await mac.window.devices(.proveWindow(claim))
        try await server.prove(owner: try await mac.owner, signature: signed.signature)
    }

    func add(to mac: MacWithDevices, named name: String = "dev-1") async throws -> DeviceServer {
        let keys = try #require(try await command("--owner", try await mac.owner))
        let server = DeviceServer(id: "id-\(name)", name: name, link: keys.link, relay: keys.relay)
        try await mac.call(.setServers([server]))
        return server
    }

    @discardableResult
    func sync(_ server: DeviceServer, of mac: MacWithDevices, over window: HostClient) async throws -> [String] {
        let trust: DeviceTrust = try await mac.window.devices(.trust(server: server.id))
        let kept = try await HostServerDevices(client: window).sync(trust).devices
        try await mac.call(.serverKeeps(server: server.id, devices: kept))
        return kept
    }

    func given(by mac: MacWithDevices) async throws -> (server: DeviceServer, window: HostClient) {
        let server = try await add(to: mac)
        let window = try await window()
        try await prove(window, by: mac)
        try await sync(server, of: mac, over: window)
        return (server, window)
    }

    func devices() throws -> [String] {
        try files.macs().flatMap { mac in
            mac.devices.map { mac.keys(of: $0).room(SwiftCryptography()).hex }
        }
    }

    func isIn(_ paired: MacWithDevices.Paired) async throws -> Bool {
        let own = try #require(try files.identity()).publicKeys.relay
        return try #require(network.relay(in: paired.room)).isMember(own)
    }
}

extension MacWithDevices {
    var owner: String {
        get async throws { try #require(try await state.delivery?.owner) }
    }
}

extension MacWithDevices.Paired {
    func call(_ server: DeviceServer, on connection: PhoneRelayConnection) async throws -> HostClient {
        let client = DeviceStand.client()
        let peer = LinkPeer(
            link: try #require(AgreementPublicKey(hex: server.link)),
            relay: try #require(SigningPublicKey(hex: server.relay))
        )
        try await client.connect(over: try await connection.openChannel(to: peer))
        return client
    }
}
