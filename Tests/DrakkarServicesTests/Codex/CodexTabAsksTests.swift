import DrakkarModel
import DrakkarProtocol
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
        var leavesOldQuestion = false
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
            printed: "Fake codex: Implement the plan.",
            leavesOldQuestion: true
        ),
        Case(
            line: "plan Do more",
            title: "Codex has a plan",
            answer: .changePlan("Less"),
            printed: "Fake codex: Less",
            leavesOldQuestion: true
        ),
    ]

    @Test func everythingATabAsksIsAnsweredAwayFromItsWindow() async throws {
        let tab = try await CodexTabStand()
        let source = try #require(tab.asks)
        source.setAnswerable(true)
        let asks = ToldAsks(of: source)
        let run = try await tab.start()
        let session = try #require(await run.session)
        var openings = 1
        for (place, one) in Self.cases.enumerated() {
            run.type(one.line)
            let ask = try await asks.ask(place)
            #expect(ask.ask.title == one.title && ask.ask.seat == AgentSeat(pane: tab.pane, session: session))
            #expect(await ask.delivery.answer(one.answer), "\(one.line)")
            #expect(await run.prints(one.printed))
            if one.leavesOldQuestion { openings += 1 }
            #expect(await run.opens(openings))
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
        #expect(await run.opens(openings + 1))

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
        #expect(await run.opens(openings + 2))
        #expect(!run.output.contains("Closed an old question"))
        run.type("/exit")
        #expect(await run.ends() == 0)
        #expect(await run.leavesNothing())
    }

    @Test func theNewWindowGoesOnWithTheTurn() async throws {
        let tab = try await CodexTabStand()
        let source = try #require(tab.asks)
        source.setAnswerable(true)
        let asks = ToldAsks(of: source)
        let run = try await tab.start()
        let session = try #require(await run.session)
        let window = try #require(await run.windowProcess)
        run.type("child ls then work")
        #expect(await (try await asks.ask()).delivery.answer(.allow))
        #expect(await run.prints("Working."))
        #expect(await run.opens(2))
        #expect(run.output.components(separatedBy: session).count == 3)
        #expect(await eventually { await run.windowProcess.map { $0 != window } ?? false })
        run.type("done")
        #expect(await run.prints("Done."))
        #expect(!run.output.contains("Interrupted."))
        #expect(tab.hooks.all.count { $0.contains(#""SessionStart""#) } == 1)
        #expect(!tab.hooks.all.contains { $0.contains(#""SessionEnd""#) || $0.contains(#""Interrupt""#) })
        #expect(run.news.compactMap { $0.event?.sessionStart }.count == 1)
        run.type("/exit")
        #expect(await run.ends() == 0)
        #expect(await run.leavesNothing())
    }

    @Test func aTextReachesTheAgentAfterAnInterruptedTurn() async throws {
        let tab = try await CodexTabStand()
        let source = try #require(tab.asks)
        source.setAnswerable(true)
        let asks = ToldAsks(of: source)
        let run = try await tab.start()
        let session = try #require(await run.session)
        let courier = try #require(tab.courier(to: session, isFromUser: true))

        run.type("run ls")
        #expect(await (try await asks.ask()).delivery.answer(.deny))
        #expect(await courier("After a denial"))
        #expect(await run.prints("Fake codex: After a denial"))

        run.type("work")
        #expect(await run.prints("Working."))
        #expect(await courier("Before Esc"))
        run.type("\u{1B}")
        #expect(await eventually { run.output.components(separatedBy: "Interrupted.").count == 3 })
        #expect(!run.output.contains("Fake codex: Before Esc"))
        #expect(await courier("After Esc"))
        #expect(await run.prints("Fake codex: After Esc"))
        let answers = run.output.components(separatedBy: "Fake codex: ").dropFirst().map { $0.prefix(6) }
        #expect(answers == ["After ", "Before", "After "])
        run.type("/exit")
        _ = await run.ends()
    }

    @Test func aTextInTheWindowKeepsItsOldQuestion() async throws {
        let tab = try await CodexTabStand()
        let source = try #require(tab.asks)
        source.setAnswerable(true)
        let asks = ToldAsks(of: source)
        let run = try await tab.start()
        _ = try #require(await run.session)
        run.type("child ls")
        let ask = try await asks.ask()
        source.take(AgentViewParams(agentID: tab.pane, hasUnsentText: true))
        #expect(await ask.delivery.answer(.allow))
        #expect(await run.prints("Child ran ls."))
        #expect(await !eventually(looks: 200) { run.openings > 1 })
        run.type("the line the old question takes")
        #expect(await run.prints("Closed an old question: Allow ls?"))
        run.type("Hello")
        #expect(await run.prints("Fake codex: Hello"))
        // It was typed before the answer, so nothing tells whether the question is still there.
        #expect(await run.opens(2))
        run.type("/exit")
        _ = await run.ends()
    }
}

extension AgentEvent {
    fileprivate var sessionStart: String? {
        if case .sessionStarted = kind { sessionID } else { nil }
    }
}
