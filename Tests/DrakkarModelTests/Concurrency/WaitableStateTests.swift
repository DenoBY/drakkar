import DrakkarModel
import DrakkarTestSupport
import Testing

@Suite(.hangGuard)
struct WaitableStateTests {
    @Test("Every change wakes all that wait, and one made before the wait is not missed")
    func change() async {
        let state = WaitableState(0)
        await state.changed { $0 != 0 }
        let waits = (0..<3).map { _ in
            Task {
                while state.withLock({ $0 }) < 2 { await state.changed { $0 < 2 } }
            }
        }
        state.change { $0 = 1 }
        state.change { $0 = 2 }
        for wait in waits { await wait.value }
    }

    @Test("A cancelled task waits no longer, nor begins to")
    func cancel() async {
        let state = WaitableState(0)
        let wait = Task { await state.changed { _ in true } }
        wait.cancel()
        await wait.value
    }
}
