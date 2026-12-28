import DrakkarHost
import DrakkarModel
import Synchronization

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
