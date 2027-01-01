import DrakkarHost
import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import Foundation
import Synchronization

package struct DeviceStand: Sendable {
    package let phone: LinkIdentity
    package let keys: PairKeys
    package let owner: SigningKey
    package let push: AgreementKey
    package let pair: DevicePair

    package init(_ name: String = "one") throws {
        let cryptography = SwiftCryptography()
        func identity() throws -> LinkIdentity {
            try LinkIdentity(
                link: cryptography.newAgreementKey(),
                relay: cryptography.newSigningKey(),
                cryptography: cryptography
            )
        }
        phone = try identity()
        let machine = try identity()
        owner = cryptography.newSigningKey()
        push = cryptography.newAgreementKey()
        keys = PairKeys(
            phone: phone.publicKeys.relay,
            mac: machine.publicKeys.relay,
            owner: try cryptography.publicKey(of: owner)
        )
        pair = DevicePair(
            device: HostEngine.DeviceID(rawValue: name),
            room: keys.room(cryptography),
            identity: machine,
            peer: phone.publicKeys,
            push: try cryptography.publicKey(of: push),
            machine: .mac(creating: .pair(phone: keys.phone, owner: keys.owner))
        )
    }

    package func phone(over socket: any RelaySocket, address: String) async -> PhoneRelayConnection {
        let connection = PhoneRelayConnection(
            socket: socket,
            address: address,
            room: pair.room,
            identity: phone,
            version: "1.0.0"
        )
        await connection.start()
        return connection
    }

    package func openChannel(on phone: PhoneRelayConnection) async throws -> LinkTransport {
        try await phone.openChannel(to: pair.identity.publicKeys)
    }

    package static func client() -> HostClient { PhoneStandIn.client() }
}

package final class FakeDevicePairs: DevicePairSource {
    private struct State {
        var pairs: [DevicePair]
        var readers: [AsyncStream<[DevicePair]>.Continuation] = []
        var news: [RelayNews] = []
    }

    private let state: Mutex<State>

    package init(_ pairs: [DevicePair] = []) {
        state = Mutex(State(pairs: pairs))
    }

    package func pairs() -> AsyncStream<[DevicePair]> {
        let (stream, reader) = AsyncStream.makeStream(of: [DevicePair].self)
        state.withLock { state in
            reader.yield(state.pairs)
            state.readers.append(reader)
        }
        return stream
    }

    package func heard(_ news: RelayNews, of pair: DevicePair) async {
        state.withLock { $0.news.append(news) }
    }

    package func set(_ pairs: [DevicePair]) {
        state.withLock { state in
            state.pairs = pairs
            for reader in state.readers { reader.yield(pairs) }
        }
    }

    package var isRead: Bool { state.withLock { !$0.readers.isEmpty } }
    package var news: [RelayNews] { state.withLock { $0.news } }
}

extension FakeRelayNetwork {
    package convenience init(_ stands: DeviceStand..., gate: Latch = Latch(isOpen: true)) {
        self.init(waitBeforeOpening: { await gate.wait() })
        for stand in stands { add(stand) }
    }

    package func add(_ stand: DeviceStand) {
        add(FakeRelay(pair: stand.keys))
    }

    package func relay(of stand: DeviceStand) -> FakeRelay? { relay(in: .pair(stand.pair.room)) }

    package func sockets(of stand: DeviceStand) -> [FakeRelaySocket] { sockets(in: .pair(stand.pair.room)) }
}

package final class HeldPausesOfLinks: Sendable {
    private let pauses = Mutex<[(duration: Duration, latch: Latch)]>([])

    package init() {}

    package func pause(_ duration: Duration) async {
        let latch = Latch()
        pauses.withLock { $0.append((duration, latch)) }
        await latch.wait()
    }

    package var durations: [Duration] { pauses.withLock { $0.map(\.duration) } }

    package func endLast() {
        pauses.withLock { $0.last?.latch }?.open()
    }
}
