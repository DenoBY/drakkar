import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// What a tab asks, answered away from its window over its real socket; `Scripts/fake-codex.sh` in place of Codex.
@Suite("Asks of a Codex tab", .serialized)
struct CodexTabAsksTests {
    private struct Case: Sendable {
        var line: String
        var title: String
        var answer: PendingAskAnswer
        var printed: String
    }

    private static let cases = [
        Case(line: "run git push", title: "Codex wants to run a command", answer: .allow, printed: "Ran git push."),
        Case(line: "run ls", title: "Codex wants to run a command", answer: .deny, printed: "Interrupted."),
        Case(
            line: "run make it",
            title: "Codex wants to run a command",
            answer: .allowSuggested(id: "1"),
            printed: #"Rule kept: {"acceptWithExecpolicyAmendment":{"execpolicy_amendment":["make"]}}"#
        ),
        Case(line: "edit a.txt b.txt", title: "Codex wants to edit 2 files", answer: .allow, printed: "Edit allowed."),
        Case(
            line: "question Drink? = Tea | Coffee ; Name? = Al",
            title: "Codex has a question",
            answer: .replies([.init(options: [1]), .init(text: "Bo")]),
            printed: "Answers: Coffee / None of the above, user_note: Bo"
        ),
        Case(
            line: "aside working Color? = Red | Blue",
            title: "Codex has a question",
            answer: .replies([.init(options: [1])]),
            printed: #"Heard: <send_user_message_question_reply>"#
        ),
        Case(
            line: "aside Name?",
            title: "Codex has a question",
            answer: .replies([.init(text: "Bo")]),
            printed: "Fake codex: <send_user_message_question_reply>"
        ),
        Case(
            line: "plan Do it",
            title: "Codex has a plan",
            answer: .startPlan(mode: nil),
            printed: "Fake codex: Implement the plan."
        ),
        Case(line: "plan Do more", title: "Codex has a plan", answer: .changePlan("Less"), printed: "Fake codex: Less"),
    ]

    @Test func everythingATabAsksIsAnsweredAwayFromItsWindow() async throws {
        let tab = try await CodexTabStand()
        let source = try #require(tab.asks)
        source.setAnswerable(true)
        let asks = ToldAsks(of: source)
        let run = try await tab.start()
        let session = try #require(await run.session)
        for (place, one) in Self.cases.enumerated() {
            run.type(one.line)
            let ask = try await asks.ask(place)
            #expect(ask.ask.title == one.title && ask.ask.seat == AgentSeat(pane: tab.pane, session: session))
            #expect(await ask.delivery.answer(one.answer), "\(one.line)")
            #expect(await run.prints(one.printed))
        }

        run.type("child ls & pwd")
        let first = try await asks.ask(Self.cases.count)
        let second = try await asks.ask(Self.cases.count + 1)
        #expect(first.ask.subagentID != nil && first.ask.subagentID == second.ask.subagentID)
        #expect(await second.delivery.answer(.allow))
        run.type("y")
        #expect(await run.prints("Child ran ls, pwd."))
        #expect(await eventually { asks.closed.contains(first.ask.id) })
        #expect(await !first.delivery.answer(.allow))

        run.type("child ls & pwd")
        let denied = try await asks.ask(Self.cases.count + 2)
        let besides = try await asks.ask(Self.cases.count + 3)
        #expect(await denied.delivery.answer(.deny))
        #expect(await run.prints("Child interrupted."))
        #expect(await eventually { asks.closed.contains(besides.ask.id) })
        let ended = AgentEvent.Kind.subagentEnded(work: nil, maybeInCopy: false)
        #expect(
            await eventually {
                run.news.contains { $0.event?.kind == ended && $0.event?.subagentID == denied.ask.subagentID }
            }
        )
        run.type("/exit")
        _ = await run.ends()
    }
}
