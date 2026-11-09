import DrakkarModel
import Testing

@Suite("A change waited for to its end")
struct ChangeToItsEndTests {
    @Test("A caller cancelled while the change runs gets the change's own result, not a cancellation")
    func cancelledCallerGetsTheResult() async throws {
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        let caller = Task {
            try await toItsEnd {
                start.yield()
                for await _ in released { break }
                // The change's own task is not the caller's: the cancellation does not reach it.
                return Task.isCancelled ? "cancelled" : "done"
            }
        }
        for await _ in started { break }
        caller.cancel()
        release.yield()
        #expect(try await caller.value == "done")
    }

    @Test("A change that fails throws its own error")
    func failureComesBack() async {
        struct Refused: Error, Equatable {}
        await #expect(throws: Refused()) { try await toItsEnd { () throws -> Int in throw Refused() } }
    }
}
