import DrakkarModel
import DrakkarTestSupport
import Synchronization
import Testing

@Suite("The background tasks of an owner, ended by its stop", .hangGuard)
struct TaskBagTests {
    @Test("Work that follows is cancelled and starts no more; work that runs is waited for to its end")
    func followingIsCancelledRunningIsAwaited() async {
        let bag = TaskBag()
        let (quiet, _) = AsyncStream.makeStream(of: Void.self)
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let steps = Mutex<[String]>([])
        bag.follow {
            for await _ in quiet {}
            steps.withLock { $0.append("follow ended") }
        }
        bag.run {
            for await _ in gate { break }
            steps.withLock { $0.append(Task.isCancelled ? "run cancelled" : "run landed") }
        }
        #expect(!bag.isEmpty)

        bag.cancelFollowing()
        bag.follow { steps.withLock { $0.append("late follow") } }
        open.yield()
        await bag.ended()
        #expect(Set(steps.withLock { $0 }) == ["follow ended", "run landed"])
        #expect(bag.isEmpty)
    }

    @Test("Work that runs after the stop still runs, and the wait waits for it")
    func runAfterTheStop() async {
        let bag = TaskBag()
        bag.cancelFollowing()
        let landed = Mutex(false)
        bag.run { landed.withLock { $0 = true } }
        await bag.ended()
        #expect(landed.withLock { $0 })
    }
}
