import DrakkarTestSupport
import Synchronization
import Testing

@testable import DrakkarState

@Suite("A dialog opens once its content is read, or after a grace", .hangGuard)
struct DialogOpeningTests {
    @Test("A quick read opens the dialog as soon as it is done, long before the grace runs out")
    func quickRead() async {
        let read = Mutex(false)
        let load = Task {
            await Task.yield()
            read.withLock { $0 = true }
        }
        await DialogOpening.wait(for: load, upTo: .seconds(600))
        #expect(read.withLock { $0 })
    }

    @Test("A read that outlasts the grace opens the dialog without it and goes on")
    func slowRead() async {
        let (release, released) = AsyncStream.makeStream(of: Never.self)
        let read = Mutex(false)
        let load = Task {
            for await _ in release {}
            read.withLock { $0 = true }
        }
        await DialogOpening.wait(for: load, upTo: .milliseconds(50))
        #expect(!read.withLock { $0 })
        released.finish()
        await load.value
        #expect(read.withLock { $0 })
    }
}
