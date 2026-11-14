import DrakkarProtocol
import DrakkarTestSupport
import Synchronization
import Testing

@Suite("Change outbox", .hangGuard)
struct ChangeOutboxTests {
    /// What an outbox sent, and the work it ran between, in order.
    private final class Record: Sendable {
        private let entries = Mutex<[String]>([])

        var all: [String] { entries.withLock { $0 } }

        var send: ChangeOutbox<String, Int>.Send {
            { key, previous, latest in self.entries.withLock { $0.append("\(key): \(previous)→\(latest)") } }
        }

        func note(_ entry: String) {
            entries.withLock { $0.append(entry) }
        }
    }

    /// A clock of the test's own: a sleep ends when the test moves it on.
    private final class Sleeps: Sendable {
        private let sleeping = Mutex<[CheckedContinuation<Void, Never>]>([])

        var count: Int { sleeping.withLock { $0.count } }

        var sleep: ChangeOutbox<String, Int>.Sleep {
            { _ in await withCheckedContinuation { continuation in self.sleeping.withLock { $0.append(continuation) } }
            }
        }

        /// Ends every sleep under way.
        func wake() {
            for continuation in sleeping.withLock({ taken in
                defer { taken = [] }; return taken
            }) {
                continuation.resume()
            }
        }
    }

    @Test("Changes of a key in a row go as one, from the first's previous to the last's latest")
    func changesOfAKeyJoin() async {
        let record = Record()
        let outbox = ChangeOutbox<String, Int>(delay: .seconds(60), send: record.send)
        outbox.keep(2, key: "a", previous: 1)
        outbox.keep(1, key: "a", previous: 2)
        await outbox.flush()
        #expect(record.all == ["a: 1→1"])
    }

    @Test("Keys go in the order they first changed")
    func keysGoInOrder() async {
        let record = Record()
        let outbox = ChangeOutbox<String, Int>(delay: .seconds(60), send: record.send)
        outbox.keep(1, key: "b", previous: 0)
        outbox.keep(1, key: "a", previous: 0)
        outbox.keep(2, key: "b", previous: 1)
        await outbox.flush()
        #expect(record.all == ["b: 0→2", "a: 0→1"])
    }

    @Test("Work of another shape runs after the changes made before it and before those made after")
    func thenRunsInItsPlace() async {
        let record = Record()
        let outbox = ChangeOutbox<String, Int>(delay: .seconds(60), send: record.send)
        outbox.keep(1, key: "a", previous: 0)
        outbox.then { record.note("then") }
        outbox.keep(1, key: "b", previous: 0)
        await outbox.flush()
        #expect(record.all == ["a: 0→1", "then", "b: 0→1"])
    }

    @Test("Changes go out after the delay, even when nothing holds the outbox")
    func goAfterTheDelayUnheld() async {
        let record = Record()
        let sleeps = Sleeps()
        do {
            let outbox = ChangeOutbox<String, Int>(delay: .seconds(60), sleep: sleeps.sleep, send: record.send)
            outbox.keep(1, key: "a", previous: 0)
            outbox.keep(2, key: "a", previous: 1)
        }
        #expect(await eventually { sleeps.count == 1 })
        #expect(record.all.isEmpty)
        sleeps.wake()
        #expect(await eventually { record.all == ["a: 0→2"] })
    }
}
