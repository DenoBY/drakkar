import DrakkarModel
import Foundation
import Synchronization
import Testing

struct ProcessOutputTests {
    @Test("Past the limit the runner waits until the caller reads, and the caller gets everything in order")
    func heldUntilRead() async throws {
        let output = ProcessOutput(limit: 4)
        output.yield(.stdout(Data([1, 2, 3])))
        #expect(output.hasRoom)
        output.yield(.stdout(Data([4, 5])))
        #expect(!output.hasRoom)
        #expect(output.waitingBytes == 5)
        let released = Mutex(false)
        let runner = Task {
            await output.waitForRoom()
            released.withLock { $0 = true }
        }
        var events = output.events.makeAsyncIterator()
        #expect(try await events.next() == .stdout(Data([1, 2, 3])))
        // Two bytes wait now, under the limit: the runner goes on.
        await runner.value
        #expect(released.withLock { $0 })
        output.yield(.exited(0))
        output.finish()
        #expect(try await events.next() == .stdout(Data([4, 5])))
        #expect(try await events.next() == .exited(0))
        #expect(try await events.next() == nil)
    }

    @Test("A caller that drops the stream is told once to the runner, whose waits end and whose output is dropped")
    func callerLeaves() async {
        let output = ProcessOutput(limit: 1)
        let told = Mutex(0)
        output.whenConsumerLeaves { told.withLock { $0 += 1 } }
        output.yield(.stdout(Data([1, 2])))
        var events: AsyncThrowingStream<ProcessEvent, any Error>? = output.events
        _ = events
        events = nil
        await output.waitForRoom()
        output.yield(.stdout(Data([3])))
        #expect(output.waitingBytes == 0)
        #expect(told.withLock { $0 } == 1)
    }

    @Test("A caller that read to the end did not leave: the runner is not told")
    func readToTheEnd() async throws {
        let output = ProcessOutput()
        let told = Mutex(0)
        output.whenConsumerLeaves { told.withLock { $0 += 1 } }
        output.yield(.exited(0))
        output.finish()
        for try await _ in output.events {}
        #expect(told.withLock { $0 } == 0)
    }

    @Test("An error ends the stream after what came before it")
    func failure() async throws {
        let output = ProcessOutput()
        output.yield(.stdout(Data([1])))
        output.finish(throwing: ProcessError.timedOut(executable: "x"))
        var events = output.events.makeAsyncIterator()
        #expect(try await events.next() == .stdout(Data([1])))
        await #expect(throws: ProcessError.timedOut(executable: "x")) { _ = try await events.next() }
    }

    @Test("The end lets the leave handler go, and with it what it holds: the runner, its program and its pipes")
    func endReleasesTheHandler() async throws {
        final class Runner: Sendable {}
        weak var released: Runner?
        let output = ProcessOutput()
        do {
            let runner = Runner()
            released = runner
            output.whenConsumerLeaves { _ = runner }
        }
        #expect(released != nil)
        output.finish()
        #expect(released == nil)
        let told = Mutex(0)
        output.whenConsumerLeaves { told.withLock { $0 += 1 } }
        var events: AsyncThrowingStream<ProcessEvent, any Error>? = output.events
        _ = events
        events = nil
        #expect(told.withLock { $0 } == 0)
    }
}
