import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@Suite("Calm status words")
struct CalmStatusWordTests {
    @Test("Working, waiting, idle and done are calm; needs you, the usage limit, errors and stopped are not")
    func calm() {
        let calm: [AgentStatus] = [.working, .waiting(agents: 1), .idle, .done]
        let loud: [AgentStatus] = [
            .needsYou, .limit(resetsAt: nil), .error, .exited(code: 1), .notFound, .stopped,
        ]
        #expect(calm.allSatisfy { $0.isCalm })
        #expect(loud.allSatisfy { !$0.isCalm })
    }

    @Test("A calm status's own word goes, its background work stays; any other word stays whole")
    func shownWord() throws {
        #expect(AgentStatus.working.shownWord("working") == "")
        #expect(AgentStatus.idle.shownWord("idle") == "")
        #expect(AgentStatus.done.shownWord("done") == "")
        let waiting = AgentStatus.waiting(agents: 1, tasks: BackgroundTaskCounts(), workspaces: 0)
        #expect(waiting.shownWord(waiting.word) == "1 agent")
        #expect(AgentStatus.waiting(agents: 0).shownWord("waiting") == "")
        // A word in place of the status's own tells something the dot does not.
        #expect(AgentStatus.working.shownWord("starting") == "starting")
        #expect(AgentStatus.idle.shownWord("merged") == "merged")
        #expect(AgentStatus.needsYou.shownWord("needs you") == "needs you")
        let reset = try #require(Calendar.current.date(byAdding: .hour, value: 2, to: Date()))
        let limit = AgentStatus.limit(resetsAt: reset)
        #expect(limit.shownWord(limit.word) == limit.word)
        #expect(AgentStatus.stopped.shownWord("stopped") == "stopped")
    }
}
