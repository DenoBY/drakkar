import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@Suite(.hangGuard)
struct HookWaitsTests {
    private let body = Array(#"{"copy": "/tmp/project/.claude/worktrees/agent-1"}"#.utf8)

    @Test func aFlowCheckIsAnsweredByItsOutputOrEmptyPastItsDeadline() async {
        let decision = Data(#"{"decision":"block"}"#.utf8)
        #expect(await HookWaits.flow(within: .seconds(3600)) { decision } == decision)
        #expect(await HookWaits.flow(within: .seconds(3600)) { nil } == nil)
        let windDown = Latch(endsOnCancellation: false)
        let late = await HookWaits.flow(within: .milliseconds(50)) {
            try? await Task.sleep(for: .seconds(3600))
            // Cancelled, the check ends only once the test has its answer: one that waited for it never comes.
            await windDown.wait()
            return decision
        }
        windDown.open()
        #expect(late == nil)
    }

    @Test func aCopyIsAnsweredByWhatItsFillDid() async {
        #expect(await HookWaits.copy(body, within: .seconds(3600)) { _ in true } == .ok)
        #expect(await HookWaits.copy(body, within: .seconds(3600)) { _ in false } == .notFound)
        let relative = Array(#"{"copy": "relative"}"#.utf8)
        #expect(await HookWaits.copy(relative, within: .seconds(3600)) { _ in true } == .badRequest)
    }

    @Test func aCopyPastItsDeadlineIsAnswered202InTimeNotOnceTheCancelledCopyWindsDown() async {
        let windDown = Latch(endsOnCancellation: false)
        let answer = await HookWaits.copy(body, within: .milliseconds(50)) { _ in
            try? await Task.sleep(for: .seconds(3600))
            // A copy that takes its time to stop: cancelled, it ends only once the test has its answer. An answer that
            // waited for it would never come, and the hang guard fails the test.
            await windDown.wait()
            return true
        }
        windDown.open()
        #expect(answer == .accepted)
    }

    @Test func reportsOfARequestWithoutAPaneAreNoneAndWaitForNothing() async {
        let asked = Mutex(false)
        let answer = await HookWaits.reports(of: nil, within: .seconds(3600)) { _ in
            asked.withLock { $0 = true }
            return nil
        }
        #expect(answer == nil)
        #expect(!asked.withLock { $0 })
    }

    @Test func reportsThatComeAsTheTimeRunsOutAreSettledAsNeverSent() async {
        let settled = Mutex<[Bool]>([])
        let late = WorkspaceReportsAnswer(text: "Reports") { sent in settled.withLock { $0.append(sent) } }
        let answer = await HookWaits.reports(of: "pane-1", within: .zero) { _ in
            await Latch().wait()
            return late
        }
        #expect(answer == nil)
        #expect(await eventually { settled.withLock { $0 } == [false] })
    }

    @Test func reportsBeforeTheTimeRunsOutAreGivenUnsettled() async {
        let settled = Mutex<[Bool]>([])
        let answer = await HookWaits.reports(of: "pane-1", within: .seconds(3600)) { agentID in
            WorkspaceReportsAnswer(text: "Reports of \(agentID)") { sent in settled.withLock { $0.append(sent) } }
        }
        #expect(answer?.text == "Reports of pane-1")
        #expect(settled.withLock { $0 }.isEmpty)
    }
}
