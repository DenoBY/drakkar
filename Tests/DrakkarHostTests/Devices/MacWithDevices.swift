import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

struct MacWithDevices {
    struct Paired {
        let phone: PhoneStandIn
        let mac: PairedMac
        let link: String
        let keys: PairKeys

        var id: String { keys.room(SwiftCryptography()).hex }
        var room: RelayRoom { .pair(keys.room(SwiftCryptography())) }
    }

    let network: FakeRelayNetwork
    let keys: FakeDeviceKeys
    let platform: RecordingPlatform
    let host: InProcessHost
    let window: HostClient
    let pauses = HeldPausesOfLinks()
    let clock = HandClock()
    let dates = HandDateClock()

    init(
        folder: URL? = nil,
        network: FakeRelayNetwork = FakeRelayNetwork(),
        keys: FakeDeviceKeys = FakeDeviceKeys(),
        agent: AgentUnderTest = .claude,
        terminals: any HostTerminals = DirectTerminals(),
        name: String = "MacBook Pro"
    ) async throws {
        self.network = network
        self.keys = keys
        platform = RecordingPlatform(terminals: terminals, relay: network)
        var seams = DeviceLinkSeams()
        seams.address = RelayAddress(host: FakeRelay.address)
        seams.random = { 1 }
        seams.now = { [clock] in clock.now }
        seams.date = { [dates] in dates.now }
        seams.pause = { [pauses] in await pauses.pause($0) }
        host = InProcessHost(
            platform: platform,
            storage: folder.map { .inFolder($0, log: .silent) } ?? .inMemory,
            agent: agent,
            liveSessions: { AsyncStream { _ in } },
            devices: DeviceParts(
                own: OwnDevices(keys: keys, machine: keys.machine, machineName: { name }),
                proxy: { nil }
            ),
            deviceSeams: seams
        )
        window = try await Self.client(of: host, as: .window)
    }

    static func client(of host: InProcessHost, as peer: HostEngine.Peer) async throws -> HostClient {
        let client = DeviceStand.client()
        try await client.connect(over: await host.engine.connectInMemory(as: peer))
        return client
    }

    func phone(
        _ model: String = "iPhone 17",
        kind: DeviceKind = .iPhone,
        identity: LinkIdentity? = nil,
        push: AgreementPublicKey? = nil
    ) throws -> PhoneStandIn {
        try PhoneStandIn(kind: kind, model: model, identity: identity, push: push) { [network] room in
            try await network.open(RelayAddress(host: FakeRelay.address), room: room, through: nil)
        }
    }

    @discardableResult
    func call<Answer: Codable & Sendable>(_ call: DeviceCall, as type: Answer.Type = DevicesState.self) async throws
        -> Answer
    {
        try await window.devices(call)
    }

    var state: DevicesState {
        get async throws { try await call(.list) }
    }

    func begin() async throws -> String {
        try await call(.begin, as: DeviceCode.self).link.revealed
    }

    func isState(_ matches: (DevicesState) -> Bool) async -> Bool {
        await eventually { matches(try await state) }
    }

    func request(of phone: PhoneStandIn) async throws -> UUID {
        try #require(
            await eventuallyRead {
                guard case .asking(let request, let code, _, _, _) = try await state.pairing, code == phone.code else {
                    return nil
                }
                return request
            }
        )
    }

    func pair(_ phone: PhoneStandIn) async throws -> Paired {
        let link = try await begin()
        async let answer = phone.pair(with: link)
        try await call(.connect(request: try await request(of: phone)))
        let mac = try await answer.get()
        #expect(await isState { $0.pairing == nil })
        return Paired(phone: phone, mac: mac, link: link, keys: phone.keys(with: mac))
    }

    func relay(of paired: Paired) throws -> FakeRelay { try #require(network.relay(in: paired.room)) }

    func codeRelay(_ link: String) throws -> FakeRelay {
        let room = try PairingLink(link, relays: [FakeRelay.address]).room(SwiftCryptography())
        return try #require(network.relay(in: .code(room)))
    }

    func client(of paired: Paired) async throws -> (phone: PhoneRelayConnection, client: HostClient) {
        let isMacThere = await eventually { try relay(of: paired).isMember(paired.mac.relay) }
        try #require(isMacThere)
        let connection = try await paired.phone.enter(paired.mac)
        return (connection, try await paired.phone.call(paired.mac, paired.link, on: connection))
    }

    func refusal(of paired: Paired) async throws -> RelayEnd? {
        let connection = try await paired.phone.enter(paired.mac)
        return await eventuallyRead { await connection.end }
    }

    func restarted(in folder: URL, keys other: FakeDeviceKeys? = nil) async throws -> MacWithDevices {
        try await MacWithDevices(folder: folder, network: network, keys: other ?? keys)
    }
}

extension HostClient {
    func devices<Answer: Codable & Sendable>(_ call: DeviceCall) async throws -> Answer {
        try await self.call(RPCMethod(call.method, changesState: call.changesState), call)
    }
}
