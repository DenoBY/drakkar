import DrakkarTestSupport
import Synchronization
import Testing

@testable import DrakkarHost

struct ReportsAnswerTests {
    @Test func answerThatComesAsTheHookTimeRunsOutIsSettledAsNeverSent() async {
        let settled = Mutex<[Bool]>([])
        let late = WorkspaceReportsAnswer(text: "Reports") { sent in settled.withLock { $0.append(sent) } }
        let answer = await HostEngine.reports(
            of: {
                await Latch().wait()
                return late
            },
            within: .zero
        )
        #expect(answer == nil)
        #expect(await eventually { settled.withLock { $0 } == [false] })
    }

    @Test func answerBeforeTheHookTimeRunsOutIsGivenUnsettled() async {
        let settled = Mutex<[Bool]>([])
        let answer = await HostEngine.reports(
            of: { WorkspaceReportsAnswer(text: "Reports") { sent in settled.withLock { $0.append(sent) } } },
            within: .seconds(3600)
        )
        #expect(answer?.text == "Reports")
        #expect(settled.withLock { $0 }.isEmpty)
    }
}
