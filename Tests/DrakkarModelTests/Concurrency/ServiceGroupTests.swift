import DrakkarModel
import DrakkarTestSupport
import Synchronization
import Testing

/// Keeps the lines it is given.
private final class KeptLines: LogBackend {
    let records = Mutex<[LogRecord]>([])

    func accepts(_ level: LogLevel, in category: LogCategory) -> Bool {
        true
    }

    func write(_ record: LogRecord) {
        records.withLock { $0.append(record) }
    }
}

@Suite("Services stopped in order at quit", .hangGuard)
struct ServiceGroupTests {
    @Test("Each service stops after the one before it has stopped")
    func inOrder() async {
        let stopped = Mutex<[String]>([])
        let names = ["channel", "state", "machines"]
        let group = ServiceGroup(
            names.map { name in
                ServiceGroup.Entry(name, within: .seconds(30)) {
                    await Task.yield()
                    stopped.withLock { $0.append(name) }
                }
            },
            log: .silent
        )
        await group.stop()
        #expect(stopped.withLock { $0 } == names)
    }

    @Test("A service that outlasts its limit is logged once, and the next one still stops")
    func missedLimit() async {
        let lines = KeptLines()
        let next = Mutex(false)
        let group = ServiceGroup(
            [
                ServiceGroup.Entry("stuck", within: .milliseconds(10)) {
                    // Only cancellation ends this sleep early.
                    try? await Task.sleep(for: .seconds(600))
                },
                ServiceGroup.Entry("next", within: .seconds(30)) { next.withLock { $0 = true } },
            ],
            log: DrakkarLog(.app, backend: lines)
        )
        await group.stop()
        #expect(next.withLock { $0 })
        let messages = lines.records.withLock { $0 }.map(\.message)
        #expect(messages.count == 1)
        #expect(messages.first?.contains("stuck") == true)
    }
}
