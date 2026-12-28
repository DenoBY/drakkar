import DrakkarHost
import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization

package struct DeviceStand: Sendable {
    package let phone: LinkIdentity
    package let keys: PairKeys
    package let owner: SigningKey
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

    package static func client() -> HostClient {
        HostClient(
            identity: HostClient.Identity(
                build: "device",
                client: ClientInfo(kind: .ios, id: "device", name: "Device"),
                capabilities: Capability.ofHost,
                requiresExactBuild: false
            )
        )
    }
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

package final class FakeRelayNetwork: RelayNetwork {
    package struct Dial: Sendable {
        package let address: RelayAddress
        package let room: RelayRoom
        package let proxy: AgentProxy?
    }

    private struct State {
        var relays: [RelayRoom: FakeRelay] = [:]
        var failures: [RelayDialFailure] = []
        var dials: [Dial] = []
        var sockets: [RelayRoom: [FakeRelaySocket]] = [:]
        var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]
        var isDown = false
    }

    private let state = Mutex(State())
    package let gate: Latch
    private let other: FakeRelayNetwork?

    /// The network of another machine: the same relay, its own changes.
    package init(beside other: FakeRelayNetwork) {
        gate = Latch(isOpen: true)
        self.other = other
    }

    package init(_ stands: DeviceStand..., gate: Latch = Latch(isOpen: true)) {
        self.gate = gate
        other = nil
        for stand in stands { add(stand) }
    }

    package func add(_ stand: DeviceStand) {
        state.withLock { $0.relays[.pair(stand.pair.room)] = FakeRelay(pair: stand.keys) }
    }

    package func fail(_ failures: RelayDialFailure...) {
        state.withLock { $0.failures += failures }
    }

    package func open(
        _ address: RelayAddress,
        room: RelayRoom,
        through proxy: AgentProxy?
    ) async throws(RelayDialFailure) -> any RelaySocket {
        state.withLock { $0.dials.append(Dial(address: address, room: room, proxy: proxy)) }
        await gate.wait()
        return try state.withLock { state throws(RelayDialFailure) in
            guard state.failures.isEmpty else { throw state.failures.removeFirst() }
            guard !state.isDown else { throw .unreachable }
            let relay = other?.madeRelay(in: room) ?? state.relays[room] ?? FakeRelay(room)
            state.relays[room] = relay
            let socket = relay.connect()
            state.sockets[room, default: []].append(socket)
            return socket
        }
    }

    private func madeRelay(in room: RelayRoom) -> FakeRelay {
        state.withLock { state in
            let relay = state.relays[room] ?? FakeRelay(room)
            state.relays[room] = relay
            return relay
        }
    }

    package func changes() -> AsyncStream<Void> {
        let (stream, listener) = AsyncStream.makeStream(of: Void.self)
        let id = UUID()
        listener.onTermination = { [weak self] _ in self?.state.withLock { $0.listeners[id] = nil } }
        state.withLock { $0.listeners[id] = listener }
        return stream
    }

    package func change() {
        for listener in state.withLock({ Array($0.listeners.values) }) { listener.yield() }
    }

    package var dials: [Dial] { state.withLock { $0.dials } }
    package var listenerCount: Int { state.withLock { $0.listeners.count } }

    /// Cuts what is open and lets nothing open until ``comeBack()``.
    package func goDown() {
        let sockets = state.withLock { state in
            state.isDown = true
            return state.relays.values.flatMap { relay in
                (state.sockets[relay.room] ?? []).map { (relay, $0) }
            }
        }
        for (relay, socket) in sockets { relay.drop(socket, code: nil) }
    }

    package func comeBack() {
        state.withLock { $0.isDown = false }
        change()
    }

    package func relay(in room: RelayRoom) -> FakeRelay? { state.withLock { $0.relays[room] } }

    package var rooms: [RelayRoom] { state.withLock { Array($0.relays.keys) } }

    package func relay(of stand: DeviceStand) -> FakeRelay? { state.withLock { $0.relays[.pair(stand.pair.room)] } }

    package func sockets(of stand: DeviceStand) -> [FakeRelaySocket] {
        state.withLock { $0.sockets[.pair(stand.pair.room)] ?? [] }
    }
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
