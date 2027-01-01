import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarLink

struct LinkStand {
    let phone: LinkIdentity
    let mac: LinkIdentity
    let pair: PairKeys
    let relay: FakeRelay

    init(burstBytes: Int = FakeRelay.usualBurstBytes) throws {
        phone = try newIdentity()
        mac = try newIdentity()
        let owner = try newIdentity().publicKeys.relay
        pair = PairKeys(phone: phone.publicKeys.relay, mac: mac.publicKeys.relay, owner: owner)
        relay = FakeRelay(pair: pair, burstBytes: burstBytes)
    }

    var machineID: MachineID { MachineID(of: mac.publicKeys.relay, cryptography: cryptography) }

    func connectPhone(
        as identity: LinkIdentity? = nil
    ) async -> (connection: PhoneRelayConnection, socket: FakeRelaySocket) {
        let socket = relay.connect()
        let connection = PhoneRelayConnection(
            socket: socket,
            address: FakeRelay.address,
            room: pair.room(cryptography),
            identity: identity ?? phone,
            version: "1.0.0"
        )
        await connection.start()
        return (connection, socket)
    }

    func connectMac() async -> (connection: MachineRelayConnection, socket: FakeRelaySocket) {
        let socket = relay.connect()
        let connection = MachineRelayConnection(
            socket: socket,
            address: FakeRelay.address,
            room: pair.room(cryptography),
            identity: mac,
            as: .mac(creating: .pair(phone: phone.publicKeys.relay, owner: pair.owner)),
            peer: phone.publicKeys
        )
        await connection.start()
        #expect(await isEntered(connection.news))
        return (connection, socket)
    }

    func isEntered(_ news: AsyncStream<RelayNews>) async -> Bool {
        for await item in news {
            if case .entered = item { return true }
        }
        return false
    }

    func openChannel(
        from phone: PhoneRelayConnection,
        to mac: MachineRelayConnection
    ) async throws -> (phone: LinkTransport, mac: LinkTransport) {
        let phoneEnd = try await phone.openChannel(to: self.mac.publicKeys)
        var arrivals = mac.transports.makeAsyncIterator()
        return (phoneEnd, try #require(await arrivals.next()))
    }
}

struct Download: Codable, Sendable, OpensStream {
    var streamId: UInt32
}

struct DownloadRequest: Codable, Sendable {
    var byteCount: Int
}

extension RPCMethod where Params == DownloadRequest, Result == Download {
    static var download: Self { Self("test.download", changesState: false) }
}

actor DownloadHost {
    private var connections: [FrameConnection] = []

    func serve(_ transports: AsyncStream<LinkTransport>) async {
        for await transport in transports { await accept(transport) }
    }

    func accept(_ transport: any HostTransport) async {
        let connection = FrameConnection(transport: transport, role: .host)
        connections.append(connection)
        await connection.start()
        Task {
            for await message in connection.rpcMessages { try? await self.answer(message, on: connection) }
        }
    }

    private func answer(_ message: [UInt8], on connection: FrameConnection) async throws {
        guard case .request(let id, let method) = try RPCEnvelope(json: message) else { return }
        guard method == RPCMethod<DownloadRequest, Download>.download.name else {
            let result = InitializeResult(
                hostId: HostID(rawValue: "host"),
                build: "1",
                protocolVersion: ProtocolVersion.current,
                capabilities: [],
                os: "linux",
                arch: "aarch64",
                hostTime: Timestamp(rawValue: 0),
                runId: UUID()
            )
            return try connection.sendRPC(try RPCCoding.encode(RPCSuccess(id: id, result: result)))
        }
        let params = try RPCCoding.decode(RPCRequest<DownloadRequest>.self, from: message).params
        try connection.sendRPC(try RPCCoding.encode(RPCSuccess(id: id, result: Download(streamId: 1))))
        let bytes = pattern(params.byteCount)
        for start in stride(from: 0, to: bytes.count, by: 32 * 1024) {
            let end = min(start + 32 * 1024, bytes.count)
            let chunk = DataChunk(
                stream: 1,
                offset: UInt64(start),
                flags: end == bytes.count ? .end : [],
                bytes: Array(bytes[start..<end])
            )
            try await connection.write(chunk)
        }
    }
}
