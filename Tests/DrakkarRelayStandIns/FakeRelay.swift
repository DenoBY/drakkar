#if DEBUG
import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization

private let cryptography = SwiftCryptography()

/// One room of the relay; keeps to `room.ts`, `pairRoom.ts` and `codeRoom.ts` of the real one.
package final class FakeRelay: Sendable {
    package static let address = "relay.test"

    private struct Pair {
        var keys: PairKeys
        var servers: [SigningPublicKey] = []
        var closure: PairClosure?
    }

    private struct Code {
        var mac: SigningPublicKey
        var phone: SigningPublicKey?
        var isBurned = false
    }

    private struct State {
        var pair: Pair?
        var code: Code?
        var members: [String: FakeRelaySocket] = [:]
        var held: [FakeRelaySocket: [RelaySocketEvent]] = [:]
        var requests: [String] = []
        var bytesToPhone = 0
        var bytesToMachines = 0
        var ignoresRemoval = false
        var hidesClosure = false
        var leastBuild: String?
        var pushes: [Push] = []
        var pushResult: PushReply.Result? = .sent
    }

    package struct Push: Sendable {
        package let channel: ChannelNumber
        package let body: PushBody
    }

    private struct Entrant {
        let role: String
        let key: SigningPublicKey
        let create: Any?
    }

    private struct Refusal: Error {
        var code: UInt16
        var last: String?
    }

    package static let usualBurstBytes = 8 << 20

    package let room: RelayRoom
    private let address: String
    private let burstBytes: Int
    private let state: Mutex<State>

    package init(_ room: RelayRoom, address: String = FakeRelay.address) {
        self.room = room
        self.address = address
        burstBytes = Self.usualBurstBytes
        state = Mutex(State())
    }

    package init(
        pair: PairKeys,
        servers: [SigningPublicKey] = [],
        burstBytes: Int = FakeRelay.usualBurstBytes
    ) {
        room = .pair(pair.room(cryptography))
        address = Self.address
        self.burstBytes = burstBytes
        state = Mutex(State(pair: Pair(keys: pair, servers: servers)))
    }

    private var number: RoomNumber {
        switch room {
        case .pair(let number), .code(let number): number
        }
    }

    package var servers: [SigningPublicKey]? { state.withLock { $0.pair?.servers } }
    package var closure: PairClosure? { state.withLock { $0.pair?.closure } }
    package var isBurned: Bool { state.withLock { $0.code?.isBurned == true } }
    package var isMade: Bool { state.withLock { $0.pair != nil || $0.code != nil } }
    package var requests: [String] { state.withLock { $0.requests } }
    package var bytesToPhone: Int { state.withLock { $0.bytesToPhone } }
    package var bytesToMachines: Int { state.withLock { $0.bytesToMachines } }

    package var ignoresRemoval: Bool {
        get { state.withLock { $0.ignoresRemoval } }
        set { state.withLock { $0.ignoresRemoval = newValue } }
    }

    /// Closes a pair and only cuts its members, as when its last word is lost on the way.
    package var hidesClosure: Bool {
        get { state.withLock { $0.hidesClosure } }
        set { state.withLock { $0.hidesClosure = newValue } }
    }

    /// The smallest build of a Mac or a server it lets in, `nil` for any.
    package var leastBuild: String? {
        get { state.withLock { $0.leastBuild } }
        set { state.withLock { $0.leastBuild = newValue } }
    }

    package var pushes: [Push] { state.withLock { $0.pushes } }

    /// What it answers to a push; `nil` leaves it without an answer.
    package var pushResult: PushReply.Result? {
        get { state.withLock { $0.pushResult } }
        set { state.withLock { $0.pushResult = newValue } }
    }

    package func answer(_ push: Push, _ result: PushReply.Result) {
        lie(Self.text(of: result, to: push))
    }

    private static func text(of result: PushReply.Result, to push: Push) -> String {
        #"{"type":"push","channel":"\#(push.channel.hex)","result":"\#(result.rawValue)"}"#
    }

    package var memberCount: Int { state.withLock { $0.members.count } }

    package func isMember(_ key: SigningPublicKey) -> Bool {
        state.withLock { $0.members[Self.name(key)] != nil }
    }

    package func loseData() {
        state.withLock { state in
            state.pair = nil
            state.code = nil
        }
        dropMembers()
    }

    package func dropMembers() {
        state.withLock { state in
            for socket in state.members.values { drop(socket, code: nil, in: &state) }
        }
    }

    package func expire() {
        state.withLock { state in
            dropAll(last: nil, in: &state)
            state.code = nil
        }
    }

    /// Says to every member what the relay itself never would.
    package func lie(_ text: String, thenClosing code: UInt16? = nil) {
        state.withLock { state in
            for socket in state.members.values {
                send(.message(.text(text)), to: socket, in: &state)
                if let code { drop(socket, code: code, in: &state) }
            }
        }
    }

    package func overflow(_ socket: FakeRelaySocket) {
        state.withLock { send(.overflowed, to: socket, in: &$0) }
    }

    package func connect() -> FakeRelaySocket {
        let socket = FakeRelaySocket(relay: self)
        socket.deliver(.message(.text(#"{"type":"challenge","nonce":"\#(Self.hex(socket.nonce))"}"#)))
        return socket
    }

    package func hold(_ socket: FakeRelaySocket) {
        state.withLock { $0.held[socket] = [] }
    }

    package func heldBytes(for socket: FakeRelaySocket) -> Int {
        state.withLock { state in
            state.held[socket, default: []].reduce(0) { sum, event in
                if case .message(.bytes(let bytes)) = event { sum + bytes.count } else { sum }
            }
        }
    }

    package func release(_ socket: FakeRelaySocket) {
        state.withLock { state in
            for event in state.held.removeValue(forKey: socket) ?? [] { socket.deliver(event) }
        }
    }

    package func drop(_ socket: FakeRelaySocket, code: UInt16?) {
        state.withLock { drop(socket, code: code, in: &$0) }
    }

    fileprivate func received(_ message: RelaySocketMessage, from socket: FakeRelaySocket) {
        state.withLock { state in
            guard let name = state.members.first(where: { $0.value === socket })?.key else {
                do throws(Refusal) {
                    try enter(message, socket, in: &state)
                } catch {
                    if let last = error.last { send(.message(.text(last)), to: socket, in: &state) }
                    drop(socket, code: error.code, in: &state)
                }
                return
            }
            switch message {
            case .bytes(let bytes): pass(bytes, from: name, socket, in: &state)
            case .text(let text):
                do throws(Refusal) {
                    try handle(text, from: name, socket, in: &state)
                } catch {
                    drop(socket, code: error.code, in: &state)
                }
            }
        }
    }

    private func pass(_ message: [UInt8], from name: String, _ socket: FakeRelaySocket, in state: inout State) {
        var bytes = message
        if bytes.first == 0x80, name != "phone", let channel = ChannelNumber(bytes[17..<25]),
            let body = PushBody(Array(bytes[25...]))
        {
            let push = Push(channel: channel, body: body)
            state.pushes.append(push)
            if let result = state.pushResult {
                send(.message(.text(Self.text(of: result, to: push))), to: socket, in: &state)
            }
            return
        }
        guard bytes.count >= 25, bytes.count <= 65536, (1..<0x80).contains(bytes[0]) else {
            drop(socket, code: 4400, in: &state)
            return
        }
        let mac = state.code.map { MachineID(of: $0.mac, cryptography: cryptography).hex }
        let machine = name == "phone" ? mac ?? Self.hex(bytes[1..<17]) : name
        let target = name == "phone" ? machine : "phone"
        guard target != name, let receiver = state.members[target] else { return }
        if target == "phone" { state.bytesToPhone += bytes.count } else { state.bytesToMachines += bytes.count }
        bytes.replaceSubrange(1..<17, with: MachineID(hex: machine)?.bytes ?? [])
        send(.message(.bytes(bytes)), to: receiver, in: &state)
    }

    private func handle(
        _ text: String,
        from name: String,
        _ socket: FakeRelaySocket,
        in state: inout State
    ) throws(Refusal) {
        guard let request = Self.object(text), let type = request["type"] as? String else {
            throw Refusal(code: 4400)
        }
        state.requests.append(type)
        let isMac = name == (state.pair?.keys.mac ?? state.code?.mac).map(Self.name)
        switch (type, room) {
        case ("servers", .pair) where isMac:
            guard try setServers(request["keys"] as? [String] ?? [], in: &state) else { return }
            send(.message(.text(text)), to: socket, in: &state)
        case ("remove", .pair) where isMac:
            if !state.ignoresRemoval { try close(.removed, request, in: &state) }
        case ("close", .pair) where name == "phone": try close(.left, request, in: &state)
        case ("burn", .code) where isMac:
            state.code?.isBurned = true
            dropAll(last: nil, in: &state)
        case ("servers", _), ("remove", _), ("close", _), ("burn", _): throw Refusal(code: 4401)
        default: send(.message(.text(#"{"type":"unknown"}"#)), to: socket, in: &state)
        }
    }

    private func setServers(_ texts: [String], in state: inout State) throws(Refusal) -> Bool {
        guard var pair = state.pair, pair.closure == nil else { return false }
        let keys = texts.compactMap { SigningPublicKey(hex: $0) }
        let all = [pair.keys.phone, pair.keys.mac, pair.keys.owner] + keys
        guard keys.count == texts.count, keys.count <= 31, Set(all).count == all.count else {
            throw Refusal(code: 4400)
        }
        for gone in pair.servers where !keys.contains(gone) {
            if let socket = state.members[Self.name(gone)] { drop(socket, code: 4401, in: &state) }
        }
        pair.servers = keys
        state.pair = pair
        return true
    }

    private func close(_ way: PairClosure.Way, _ request: [String: Any], in state: inout State) throws(Refusal) {
        guard var pair = state.pair, pair.closure == nil else { return }
        guard let signature = (request["signature"] as? String).flatMap({ Signature(hex: $0) }) else {
            throw Refusal(code: 4400)
        }
        let closure = PairClosure(way: way, signature: signature, keys: pair.keys)
        guard
            closure.isGenuine(
                room: number,
                phone: pair.keys.phone,
                owner: pair.keys.owner,
                cryptography: cryptography
            )
        else { throw Refusal(code: 4401) }
        pair.closure = closure
        state.pair = pair
        if state.hidesClosure {
            for socket in state.members.values { drop(socket, code: nil, in: &state) }
            return
        }
        dropAll(last: Self.text(of: closure), in: &state)
    }

    private func enter(_ message: RelaySocketMessage, _ socket: FakeRelaySocket, in state: inout State)
        throws(Refusal)
    {
        guard case .text(let text) = message, !socket.hasTried.exchange(true, ordering: .relaxed),
            let auth = Self.object(text), auth["type"] as? String == "auth", let role = auth["role"] as? String,
            let byte: UInt8 = ["phone": 1, "mac": 2, "server": 3][role],
            let key = (auth["key"] as? String).flatMap({ SigningPublicKey(hex: $0) }),
            let signature = (auth["signature"] as? String).flatMap({ Signature(hex: $0) }),
            (auth["app"] != nil) == (role == "phone"), auth["build"] == nil || role != "phone",
            auth["create"] == nil || role == "mac"
        else { throw Refusal(code: 4400) }
        let signed =
            Array("drakkar-relay-auth/1".utf8) + cryptography.sha256(Array(address.utf8)) + number.bytes
            + [byte] + socket.nonce
        guard cryptography.isValid(signature, of: signed, by: key) else { throw Refusal(code: 4401) }
        if role != "phone", let least = state.leastBuild {
            guard let build = auth["build"] as? String, !build.numericallyPrecedes(least) else {
                throw Refusal(code: 4426)
            }
        }
        let entrant = Entrant(role: role, key: key, create: auth["create"])
        let isCreated =
            switch room {
            case .pair: try admitToPair(entrant, in: &state)
            case .code: try admitToCode(entrant, in: &state)
            }

        let name = role == "phone" ? "phone" : Self.name(key)
        let previous = state.members.updateValue(socket, forKey: name)
        if let previous { drop(previous, code: 4409, in: &state) }
        let visible = state.members.keys.filter { ($0 == "phone") != (name == "phone") }
        let online = visible.map { "\"\($0)\"" }.joined(separator: ",")
        send(.message(.text(welcome(online: online, isCreated: isCreated))), to: socket, in: &state)
        if previous == nil { announce(name, isOnline: true, in: &state) }
    }

    private func admitToPair(_ entrant: Entrant, in state: inout State) throws(Refusal) -> Bool {
        let isNew = state.pair == nil
        let pair = if let made = state.pair { made } else { try newPair(entrant) }
        state.pair = pair
        let isMember =
            switch entrant.role {
            case "phone": pair.keys.phone == entrant.key
            case "mac": pair.keys.mac == entrant.key
            default: pair.servers.contains(entrant.key)
            }
        guard isMember else { throw Refusal(code: 4401) }
        if pair.closure != nil, state.hidesClosure { throw Refusal(code: 4503) }
        if let closure = pair.closure { throw Refusal(code: 4410, last: Self.text(of: closure)) }
        return isNew
    }

    private func newPair(_ entrant: Entrant) throws(Refusal) -> Pair {
        guard entrant.role == "mac", let create = entrant.create else { throw Refusal(code: 4404) }
        guard let keys = create as? [String: String],
            let phone = keys["phone"].flatMap({ SigningPublicKey(hex: $0) }),
            let owner = keys["owner"].flatMap({ SigningPublicKey(hex: $0) })
        else { throw Refusal(code: 4400) }
        let pair = PairKeys(phone: phone, mac: entrant.key, owner: owner)
        guard pair.areDistinct, pair.room(cryptography) == number else { throw Refusal(code: 4401) }
        return Pair(keys: pair)
    }

    private func admitToCode(_ entrant: Entrant, in state: inout State) throws(Refusal) -> Bool {
        guard var code = state.code else {
            guard entrant.role == "mac", entrant.create as? Bool == true else { throw Refusal(code: 4404) }
            state.code = Code(mac: entrant.key)
            return true
        }
        if code.isBurned { throw Refusal(code: 4423) }
        if entrant.role == "mac", entrant.key == code.mac { return false }
        guard entrant.role == "phone", entrant.key != code.mac else { throw Refusal(code: 4401) }
        if let phone = code.phone, phone != entrant.key { throw Refusal(code: 4423) }
        code.phone = entrant.key
        state.code = code
        return false
    }

    private func dropAll(last: String?, in state: inout State) {
        let sockets = Array(state.members.values)
        // First, so that nobody is told about the others leaving.
        state.members = [:]
        for socket in sockets {
            if let last { send(.message(.text(last)), to: socket, in: &state) }
            drop(socket, code: 4410, in: &state)
        }
    }

    package static func text(of closure: PairClosure) -> String {
        let keys = closure.keys
        return """
            {"type":"closed","how":"\(closure.way.rawValue)","signature":"\(closure.signature.hex)",\
            "phone":"\(keys.phone.hex)","mac":"\(keys.mac.hex)","owner":"\(keys.owner.hex)"}
            """
    }

    private static func object(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private static func name(_ key: SigningPublicKey) -> String {
        MachineID(of: key, cryptography: cryptography).hex
    }

    private func drop(_ socket: FakeRelaySocket, code: UInt16?, in state: inout State) {
        if let name = state.members.first(where: { $0.value === socket })?.key {
            state.members[name] = nil
            announce(name, isOnline: false, in: &state)
        }
        if let code { send(.closed(code: code), to: socket, in: &state) }
        socket.finish()
    }

    private func welcome(online: String, isCreated: Bool) -> String {
        """
        {"type":"welcome","id":"phone","created":\(isCreated),"online":[\(online)],"minApp":"0.0.0","limits":{\
        "messageBytes":65536,"bytesPerSecond":1048576,"burstBytes":\(burstBytes),"messagesPerSecond":200,\
        "burstMessages":1600}}
        """
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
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

package final class FakeRelaySocket: RelaySocket, Hashable {
    package let incoming: AsyncStream<RelaySocketEvent>
    fileprivate let nonce = cryptography.randomBytes(32)
    fileprivate let hasTried = Atomic(false)
    package let takes = Mutex(true)
    private let isClosed = Atomic(false)
    private let continuation: AsyncStream<RelaySocketEvent>.Continuation
    private let stuck = Mutex<[CheckedContinuation<Void, Never>]>([])
    private let relay: FakeRelay
    private let checks = Mutex<[Duration]>([])

    fileprivate init(relay: FakeRelay) {
        self.relay = relay
        (incoming, continuation) = AsyncStream.makeStream()
    }

    package func send(_ message: RelaySocketMessage) async throws(TransportClosed) {
        if !takes.withLock({ $0 }) {
            await withCheckedContinuation { continuation in stuck.withLock { $0.append(continuation) } }
        }
        guard !isClosed.load(ordering: .acquiring) else { throw TransportClosed() }
        relay.received(message, from: self)
    }

    package func checkNow(within patience: Duration) async {
        checks.withLock { $0.append(patience) }
    }

    package var checkCount: Int { patienceOfChecks.count }
    package var patienceOfChecks: [Duration] { checks.withLock(\.self) }

    package func close() async {
        relay.drop(self, code: nil)
    }

    package var isOpen: Bool { !isClosed.load(ordering: .acquiring) }

    package var isStuck: Bool { stuck.withLock { !$0.isEmpty } }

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

    package static func == (one: FakeRelaySocket, other: FakeRelaySocket) -> Bool { one === other }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}
#endif
