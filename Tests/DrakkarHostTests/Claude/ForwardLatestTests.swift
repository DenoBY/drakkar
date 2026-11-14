import DrakkarTestSupport
import Synchronization
import Testing

@testable import DrakkarHost

/// A live stream of the latest state: what comes while a write waits for the client.
@Suite("The latest state of a live stream", .hangGuard)
struct ForwardLatestTests {
    @Test("Values that come while a write waits give way to the latest, whose lines build on what was written")
    func valuesWhileAWriteWaits() async {
        let writing = AsyncStream.makeStream(of: Void.self)
        let release = AsyncStream.makeStream(of: Void.self)
        let taken = AsyncStream.makeStream(of: Void.self)
        let pulls = Mutex(0)
        let values = AsyncStream<Int> {
            let pull = pulls.withLock { pulls in
                pulls += 1
                return pulls
            }
            switch pull {
            case 1:
                return 1
            case 2:
                // The first value is being written: the next ones come while it waits.
                for await _ in writing.stream { break }
                return 2
            case 3, 4:
                return pull
            default:
                // The reader asks past the last value only once it has kept it.
                taken.continuation.yield()
                return nil
            }
        }
        let written = Mutex<[[String]]>([])
        let forwarding = Task {
            await SessionsService.forwardLatest(values, state: 0) { sent, value -> [String] in
                defer { sent = value }
                return ["\(sent) to \(value)"]
            } write: { lines in
                let isFirst = written.withLock { written in
                    written.append(lines)
                    return written.count == 1
                }
                if isFirst {
                    writing.continuation.yield()
                    for await _ in release.stream { break }
                }
                return true
            }
        }
        for await _ in taken.stream { break }
        release.continuation.yield()
        await forwarding.value
        #expect(written.withLock { $0 } == [["0 to 1"], ["1 to 4"]])
    }

    @Test("A write that can no longer go ends the forwarding before the values end")
    func failedWriteEnds() async {
        let (values, continuation) = AsyncStream.makeStream(of: Int.self)
        continuation.yield(1)
        let writes = Mutex(0)
        await SessionsService.forwardLatest(values, state: ()) { _, value in
            [value]
        } write: { _ in
            writes.withLock { $0 += 1 }
            return false
        }
        continuation.yield(2)
        #expect(writes.withLock { $0 } == 1)
    }
}
