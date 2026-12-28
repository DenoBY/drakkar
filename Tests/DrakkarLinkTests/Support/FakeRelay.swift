import DrakkarProtocol
import Foundation
import Synchronization

@testable import DrakkarLink

/// Keeps to `room.ts` of the real relay.
final class FakeRelay: Sendable {
    static let address = "relay.test"

    private struct State {
        var members: [String: FakeRelaySocket] = [:]
        var held: [FakeRelaySocket: [RelaySocketEvent]] = [:]
    }

    let pair: PairKeys
    private let servers: [SigningPublicKey]
    private let state = Mutex(State())

    init(pair: PairKeys, servers: [SigningPublicKey] = []) {
        self.pair = pair
        self.servers = servers
    }

    var room: RoomNumber { pair.room(cryptography) }

    func connect() -> FakeRelaySocket {
        let socket = FakeRelaySocket(relay: self)
        socket.deliver(.message(.text(#"{"type":"challenge","nonce":"\#(socket.challenge)"}"#)))
        return socket
    }

    func hold(_ socket: FakeRelaySocket) {
        state.withLock { $0.held[socket] = [] }
    }

    func heldBytes(for socket: FakeRelaySocket) -> Int {
        state.withLock { state in
            state.held[socket, default: []].reduce(0) { sum, event in
                if case .message(let message) = event { sum + message.byteCount } else { sum }
            }
        }
    }

    func release(_ socket: FakeRelaySocket) {
        state.withLock { state in
            for event in state.held.removeValue(forKey: socket) ?? [] { socket.deliver(event) }
        }
    }

    func drop(_ socket: FakeRelaySocket, code: UInt16?) {
        state.withLock { drop(socket, code: code, in: &$0) }
    }

    fileprivate func received(_ message: RelaySocketMessage, from socket: FakeRelaySocket) {
        state.withLock { state in
            guard let name = state.members.first(where: { $0.value === socket })?.key else {
                enter(message, socket, in: &state)
                return
            }
            guard case .bytes(var bytes) = message else { return }
            guard bytes.count >= 25, bytes.count <= 65536, (1..<0x80).contains(bytes[0]) else {
                drop(socket, code: 4400, in: &state)
                return
            }
            let target = name == "phone" ? Hex.text(of: bytes[1..<17]) : "phone"
            guard target != name, let receiver = state.members[target] else { return }
            if name != "phone" { bytes.replaceSubrange(1..<17, with: Hex.bytes(of: name) ?? []) }
            send(.message(.bytes(bytes)), to: receiver, in: &state)
        }
    }

    private func enter(_ message: RelaySocketMessage, _ socket: FakeRelaySocket, in state: inout State) {
        guard case .text(let text) = message, !socket.hasTried.exchange(true, ordering: .relaxed),
            let auth = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
            auth["type"] as? String == "auth", let role = auth["role"] as? String,
            let key = (auth["key"] as? String).flatMap({ SigningPublicKey(hex: $0) }),
            let signature = (auth["signature"] as? String).flatMap({ Signature(hex: $0) })
        else { return drop(socket, code: 4400, in: &state) }
        let roles: [String: (byte: UInt8, keys: [SigningPublicKey])] = [
            "phone": (1, [pair.phone]), "mac": (2, [pair.mac]), "server": (3, servers),
        ]
        guard let known = roles[role], known.keys.contains(key) else { return drop(socket, code: 4401, in: &state) }
        let signed =
            Array("drakkar-relay-auth/1".utf8) + cryptography.sha256(Array(Self.address.utf8)) + room.bytes
            + [known.byte] + socket.challenge.bytes
        guard cryptography.isValid(signature, of: signed, by: key) else { return drop(socket, code: 4401, in: &state) }

        let name = role == "phone" ? "phone" : MachineID(of: key, cryptography: cryptography).hex
        let previous = state.members.updateValue(socket, forKey: name)
        if let previous { drop(previous, code: 4409, in: &state) }
        let visible = state.members.keys.filter { ($0 == "phone") != (name == "phone") }
        let online = visible.map { "\"\($0)\"" }.joined(separator: ",")
        send(.message(.text(welcomeText(online: online))), to: socket, in: &state)
        if previous == nil { announce(name, isOnline: true, in: &state) }
    }

    private func drop(_ socket: FakeRelaySocket, code: UInt16?, in state: inout State) {
        if let name = state.members.first(where: { $0.value === socket })?.key {
            state.members[name] = nil
            announce(name, isOnline: false, in: &state)
        }
        if let code { send(.closed(code: code), to: socket, in: &state) }
        socket.finish()
    }

    private func announce(_ name: String, isOnline: Bool, in state: inout State) {
        for (member, socket) in state.members where (member == "phone") != (name == "phone") {
            let text = #"{"type":"presence","id":"\#(name)","online":\#(isOnline)}"#
            send(.message(.text(text)), to: socket, in: &state)
        }
    }

    private func send(_ event: RelaySocketEvent, to socket: FakeRelaySocket, in state: inout State) {
        if state.held[socket] != nil { state.held[socket]?.append(event) } else { socket.deliver(event) }
    }
}

final class FakeRelaySocket: RelaySocket, Hashable {
    let incoming: AsyncStream<RelaySocketEvent>
    let challenge = Challenge(leading: cryptography.randomBytes(32))
    fileprivate let hasTried = Atomic(false)
    let takes = Mutex(true)
    private let isClosed = Atomic(false)
    private let continuation: AsyncStream<RelaySocketEvent>.Continuation
    private let stuck = Mutex<[CheckedContinuation<Void, Never>]>([])
    private let relay: FakeRelay

    fileprivate init(relay: FakeRelay) {
        self.relay = relay
        (incoming, continuation) = AsyncStream.makeStream()
    }

    func send(_ message: RelaySocketMessage) async throws(TransportClosed) {
        if !takes.withLock({ $0 }) {
            await withCheckedContinuation { continuation in stuck.withLock { $0.append(continuation) } }
        }
        guard !isClosed.load(ordering: .acquiring) else { throw TransportClosed() }
        relay.received(message, from: self)
    }

    func close() async {
        relay.drop(self, code: nil)
    }

    var isStuck: Bool { stuck.withLock { !$0.isEmpty } }

    fileprivate func deliver(_ event: RelaySocketEvent) {
        continuation.yield(event)
    }

    fileprivate func finish() {
        isClosed.store(true, ordering: .releasing)
        continuation.finish()
        for waiting in stuck.withLock({ stuck in
            defer { stuck = [] }
            return stuck
        }) { waiting.resume() }
    }

    static func == (one: FakeRelaySocket, other: FakeRelaySocket) -> Bool { one === other }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}
