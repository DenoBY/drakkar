import DrakkarHost
import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization

/// What the app on a phone does to be paired and to call the Mac after it, over the rooms `dial` opens.
package final class PhoneStandIn: Sendable {
    package typealias Dial = @Sendable (RelayRoom) async throws -> any RelaySocket

    package let identity: LinkIdentity
    package let push: AgreementPublicKey
    private let kind: DeviceKind
    private let model: String
    private let address: String
    private let dial: Dial
    private let shown = Mutex<PhonePairing?>(nil)
    private let connection = Mutex<PlainRelayConnection?>(nil)
    private let given = Mutex<PairedMac?>(nil)

    package init(
        kind: DeviceKind = .iPhone,
        model: String = "iPhone 17",
        address: String = FakeRelay.address,
        identity: LinkIdentity? = nil,
        push: AgreementPublicKey? = nil,
        dial: @escaping Dial
    ) throws {
        let cryptography = SwiftCryptography()
        self.identity = try identity ?? LinkIdentity.new(cryptography)
        self.push = try push ?? cryptography.publicKey(of: cryptography.newAgreementKey())
        self.kind = kind
        self.model = model
        self.address = address
        self.dial = dial
    }

    package var answer: PairedMac? { given.withLock { $0 } }
    package var code: String? { shown.withLock { $0?.code } }

    /// `keepsAnswer` false stops at the answer, as an app that quit before it saved it.
    package func pair(
        with text: String,
        keepsAnswer: Bool = true
    ) async throws -> Result<PairedMac, PhonePairing.End> {
        let link = try PairingLink(text, relays: [address])
        return try await pair(
            PhonePairing(link: link, identity: identity, push: push, kind: kind, model: model),
            keepsAnswer: keepsAnswer
        )
    }

    package func pairAgain() async throws -> Result<PairedMac, PhonePairing.End> {
        guard let pairing = shown.withLock({ $0 }) else { throw CancellationError() }
        return try await pair(pairing, keepsAnswer: true)
    }

    private func pair(
        _ pairing: PhonePairing,
        keepsAnswer: Bool
    ) async throws -> Result<PairedMac, PhonePairing.End> {
        var pairing = pairing
        while true {
            shown.withLock { $0 = pairing }
            let socket: any RelaySocket
            do {
                socket = try await dial(.code(pairing.room))
            } catch let failure as RelayDialFailure where failure != .cancelled {
                try await Task.sleep(for: .milliseconds(20))
                continue
            }
            let connection = PlainRelayConnection(
                socket: socket,
                address: address,
                room: pairing.room,
                identity: pairing.entry,
                as: .phone(version: "1.0.0")
            )
            self.connection.withLock { $0 = connection }
            await connection.start()
            let answer = await ask(&pairing, over: connection, keepsAnswer: keepsAnswer)
            if Task.isCancelled { await connection.close() }
            let end = await connection.ended()
            shown.withLock { $0 = pairing }
            if let answer { return .success(answer) }
            switch pairing.next(after: end) {
            case .over(let end): return .failure(end)
            case .enterNow: break
            case .enterLater: try await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    private func ask(
        _ pairing: inout PhonePairing,
        over connection: PlainRelayConnection,
        keepsAnswer: Bool
    ) async -> PairedMac? {
        var answer: PairedMac?
        for await news in connection.news {
            switch news {
            case .entered:
                pairing.entered()
                await connection.send(pairing.hello)
            case .presence(.machine, isOnline: true): await connection.send(pairing.hello)
            case .arrived(let envelope):
                guard let mac = pairing.receive(envelope) else { continue }
                answer = mac
                given.withLock { $0 = mac }
                if keepsAnswer, let saved = pairing.saved() {
                    await connection.send(saved)
                } else {
                    await connection.close()
                }
            default: break
            }
        }
        return answer
    }

    package func cancel() async {
        guard let goodbye = shown.withLock({ $0?.goodbye }) else { return }
        await connection.withLock { $0 }?.send(goodbye)
    }

    package func keys(with mac: PairedMac) -> PairKeys {
        PairKeys(phone: identity.publicKeys.relay, mac: mac.relay, owner: mac.owner)
    }

    package func enter(_ mac: PairedMac) async throws -> PhoneRelayConnection {
        let room = keys(with: mac).room(SwiftCryptography())
        let connection = PhoneRelayConnection(
            socket: try await dial(.pair(room)),
            address: address,
            room: room,
            identity: identity,
            version: "1.0.0"
        )
        await connection.start()
        return connection
    }

    package func call(_ mac: PairedMac, _ text: String, on connection: PhoneRelayConnection) async throws -> HostClient
    {
        let link = try PairingLink(text, relays: [address]).mac
        let client = DeviceStand.client()
        try await client.connect(
            over: try await connection.openChannel(to: LinkPeer(link: link, relay: mac.relay))
        )
        return client
    }
}

package final class FakeDeviceKeys: DeviceKeyStore {
    private struct State {
        var kept: SecretValue?
        var failure: DeviceKeyFailure?
        var reads: [Bool] = []
        var writes = 0
        var hardware: String?
    }

    private let state: Mutex<State>
    private let gate: Latch

    package init(gate: Latch = Latch(isOpen: true)) {
        self.gate = gate
        state = Mutex(State(hardware: "this Mac"))
    }

    package init(copiedFrom other: FakeDeviceKeys, to hardware: String) {
        gate = Latch(isOpen: true)
        state = Mutex(State(kept: other.kept, hardware: hardware))
    }

    package func machine() throws(DeviceKeyFailure) -> MachineFingerprint {
        guard let hardware else { throw DeviceKeyFailure(sentence: "Which Mac?") }
        return MachineFingerprint(ofHardware: hardware)
    }

    package var hardware: String? {
        get { state.withLock { $0.hardware } }
        set { state.withLock { $0.hardware = newValue } }
    }

    package func keys(mayAsk: Bool) async throws(DeviceKeyFailure) -> SecretValue? {
        state.withLock { $0.reads.append(mayAsk) }
        await gate.wait()
        return try state.withLock { state throws(DeviceKeyFailure) in
            if let failure = state.failure { throw failure }
            return state.kept
        }
    }

    package func keep(_ keys: SecretValue) async throws(DeviceKeyFailure) {
        try state.withLock { state throws(DeviceKeyFailure) in
            if let failure = state.failure { throw failure }
            state.kept = keys
            state.writes += 1
        }
    }

    package func refuse(_ sentence: String?) {
        state.withLock { $0.failure = sentence.map(DeviceKeyFailure.init(sentence:)) }
    }

    package func lose() {
        state.withLock { $0.kept = nil }
    }

    package var reads: [Bool] { state.withLock { $0.reads } }
    package var writes: Int { state.withLock { $0.writes } }
    package var kept: SecretValue? { state.withLock { $0.kept } }
}
