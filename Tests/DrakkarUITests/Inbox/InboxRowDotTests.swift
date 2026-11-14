import DrakkarModel
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The dot of an Inbox row")
struct InboxRowDotTests {
    private static let failure = InboxItem.Kind.failure(reason: "Run failed", lastOutput: nil)

    @Test("A read failure has a grey dot, and its word stays red")
    func readFailureIsGrey() {
        let look = InboxItemLook.of(Self.failure)
        #expect(look.rowDot(isAsking: false) == .quiet)
        #expect(look.word == "failed")
        #expect(look.color == Theme.Color.statusError)
    }

    @Test("A read failure being run again keeps the working dot")
    func readFailureRunAgainIsBlue() {
        #expect(InboxItemLook.runningAgain.rowDot(isAsking: false) == .working)
    }

    @Test("An unread failure keeps its colour")
    func unreadFailureIsRed() {
        #expect(InboxItemLook.of(Self.failure).rowDot(isAsking: true) == .error)
    }

    @Test("A read question without an answer still asks, so it stays yellow")
    func readQuestionIsYellow() {
        let look = InboxItemLook.of(.question(options: [], answer: nil))
        #expect(look.rowDot(isAsking: true) == .waiting)
    }

    @Test("A read task in queue keeps its ring")
    func queuedTaskIsRing() {
        #expect(InboxItemLook.started(.queued).rowDot(isAsking: false) == .idle)
    }

    @Test("A read report has a grey dot, and its word stays green")
    func readReportIsGrey() {
        let look = InboxItemLook.of(.digest)
        #expect(look.rowDot(isAsking: false) == .quiet)
        #expect(look.color == Theme.Color.statusDone)
    }

    @Test("The grey dot is filled with the idle colour")
    func quietFill() {
        #expect(DotStyle.quiet.fill == Theme.Color.statusIdle)
    }
}
