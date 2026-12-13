import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// What the host keeps of questions between the answer to `ask.question` and the start of their stream.
@Suite("Ask runs", .hangGuard)
struct AskRunsTests {
    private static func run() -> AskRuns.Run {
        AskRuns.Run(task: Task { true }, stop: ProcessStop())
    }

    @Test("A question whose stream never starts is forgotten after the limit, with the stop that came for it")
    func expectationExpires() async {
        let runs = AskRuns(stopLimit: .zero, expectationLimit: .milliseconds(50))
        let id = UUID()
        await runs.expect(id)
        #expect(await runs.stop(id))
        #expect(await eventually { await !runs.awaitsStreams })
    }

    @Test("A stream that starts in time keeps nothing behind, refused when a stop came first")
    func streamStarts() async {
        let runs = AskRuns(stopLimit: .zero, expectationLimit: .seconds(3600))
        let started = UUID()
        await runs.expect(started)
        #expect(await runs.add(started, Self.run) != nil)
        let stopped = UUID()
        await runs.expect(stopped)
        #expect(await runs.stop(stopped))
        #expect(await runs.add(stopped, Self.run) == nil)
        #expect(await !runs.awaitsStreams)
    }
}
