import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

private let session = CodexHookSamples.session
private let subagent = "01a2b975-aa29-76e1-aac6-400e6895f666"
private let other = "01a2b975-aa29-76e1-aac6-400e6895f777"

@Suite(.hangGuard)
struct CodexWindowRenewalTests {
    private func ask(_ id: Int, by thread: String, in tab: CodexAskingTab) async throws -> PendingAsk {
        let place = tab.told.appeared.count
        tab.server.ask(
            "item/commandExecution/requestApproval",
            id,
            in: thread,
            ["kind": "command", "itemId": .string("exec-\(id)"), "command": "ls", "cwd": "/p"]
        )
        tab.waits(session, subagent: thread == session ? nil : thread)
        return try await tab.ask(place)
    }

    private func goesOn(_ thread: String, in tab: CodexAskingTab) {
        tab.server.set(FakeCodexServer.active, of: thread)
    }

    private func rests(_ thread: String, in tab: CodexAskingTab) {
        tab.server.set(FakeCodexServer.idle, of: thread)
    }

    // MARK: - Subagents

    @Test(arguments: [PendingAskAnswer.allow, .deny])
    func aSubagentsAnsweredQuestionBringsOneNewWindow(_ answer: PendingAskAnswer) async throws {
        let tab = try CodexAskingTab()
        goesOn(session, in: tab)
        let ask = try await ask(5, by: subagent, in: tab)
        #expect(await tab.give(answer, to: ask))
        rests(subagent, in: tab)
        #expect(await tab.isAskedForWindow())
        try tab.takeRequest()
        #expect(await tab.isLeftAlone())
        #expect(await eventually { tab.server.openConnections == 0 })
        // The turn goes on without a word of ours.
        let asked = Set(tab.server.calls.map(\.method))
        #expect(asked == ["initialize", "thread/resume", "thread/loaded/list", "thread/read"])
    }

    @Test func theWindowStaysWhileASubagentCouldStillAsk() async throws {
        let tab = try CodexAskingTab()
        goesOn(session, in: tab)
        goesOn(other, in: tab)
        let (first, second) = (try await ask(5, by: subagent, in: tab), try await ask(6, by: subagent, in: tab))
        #expect(await tab.give(.allow, to: first))
        #expect(await tab.isLeftAlone())
        #expect(await tab.give(.allow, to: second))
        #expect(await tab.isLeftAlone())
        rests(subagent, in: tab)
        #expect(await tab.isLeftAlone())
        rests(other, in: tab)
        #expect(await tab.isAskedForWindow())
    }

    @Test func theWindowClosesTheQuestionOfTheAgentItself() async throws {
        let tab = try CodexAskingTab()
        let ask = try await ask(5, by: session, in: tab)
        #expect(await tab.give(.allow, to: ask))
        #expect(await tab.isLeftAlone())
    }

    @Test func theWindowStaysWhileItAsksForTheAgentItself() async throws {
        let tab = try CodexAskingTab()
        let ofSubagent = try await ask(5, by: subagent, in: tab)
        _ = try await ask(6, by: session, in: tab)
        #expect(await tab.give(.deny, to: ofSubagent))
        #expect(await tab.isLeftAlone())
        tab.server.resolve(6)
        #expect(await tab.isAskedForWindow())
    }

    /// The user may have begun to answer it there, which the window does not tell.
    @Test func aQuestionTheAgentLeftThereKeepsTheWindowUntilTheUserWrites() async throws {
        let tab = try CodexAskingTab()
        try tab.hook("PostToolUse", CodexAskingTab.leftQuestion)
        let (left, ask) = (try await tab.ask(), try await ask(5, by: subagent, in: tab))
        #expect(await tab.give(.deny, to: ask))
        #expect(await tab.isLeftAlone())
        #expect(await tab.give(.replies([.init(text: "Yes")]), to: left))
        let steered = tab.server.calls(of: "turn/steer").first?["input"]?.arrayValue?.first?["text"]?.stringValue
        try tab.prompt(try #require(steered))
        #expect(await tab.isLeftAlone())
        try tab.prompt("Go on")
        #expect(await tab.isAskedForWindow())
    }

    @Test func aMenuOfAPlanKeepsTheWindow() async throws {
        let tab = try await CodexAskingTab.withAnsweredSubagent()
        tab.server.end(turn: "t1", with: [["type": "plan", "text": "# Do it"]])
        rests(session, in: tab)
        rests(subagent, in: tab)
        #expect(await tab.isLeftAlone())
        goesOn(session, in: tab)
        #expect(await tab.isAskedForWindow())
    }

    @Test func anotherConversationHasNoOldQuestion() async throws {
        let tab = try await CodexAskingTab.withAnsweredSubagent()
        tab.shows(other)
        await tab.hears()
        rests(subagent, in: tab)
        #expect(await tab.isLeftAlone())
    }

    @Test func aLostConnectionIsMadeAgain() async throws {
        let tab = try await CodexAskingTab.withAnsweredSubagent()
        #expect(await eventually { !tab.server.calls(of: "thread/loaded/list").isEmpty })
        tab.server.drop()
        rests(subagent, in: tab)
        #expect(await tab.isAskedForWindow())
    }

    // MARK: - Plans

    @Test(arguments: [PendingAskAnswer.startPlan(mode: nil), .changePlan("Shorter")])
    func anAnsweredPlanBringsANewWindowOnceItsTurnRuns(_ answer: PendingAskAnswer) async throws {
        let tab = try CodexAskingTab()
        tab.server.end(turn: "t1", with: [["type": "plan", "text": "# Do it"]])
        tab.goes(.idle)
        let ask = try await tab.ask()
        #expect(await tab.give(answer, to: ask))
        #expect(await tab.isLeftAlone())
        try tab.prompt(answer == .changePlan("Shorter") ? "Shorter" : "Implement the plan.")
        goesOn(session, in: tab)
        #expect(await tab.isAskedForWindow())
    }

    @Test func aPlanAnsweredInItsWindowIsNotAskedAboutAgain() async throws {
        let tab = try CodexAskingTab()
        tab.server.end(turn: "t1", with: [["type": "plan", "text": "# Do it"]])
        tab.goes(.idle)
        let ask = try await tab.ask()
        #expect(ask.closingKeys == [.enter, .escape, .controlC, .digit(1), .digit(2), .digit(3)])
        tab.told.appeared.first?.delivery.release()
        for isAnswerable in [false, true] { tab.asks.setAnswerable(isAnswerable) }
        tab.goes(.idle)
        await tab.hears()
        #expect(await !eventually(looks: 40) { tab.told.appeared.count > 1 })
        #expect(tab.closed.isEmpty)
        #expect(await tab.isLeftAlone())
        tab.server.end(turn: "t2", with: [["type": "plan", "text": "# Do it better"]])
        tab.goes(.idle)
        #expect(try await tab.ask(1).content == .plan(PendingAsk.Text("# Do it better")))
    }

    @Test func aPlanNobodyAnsweredIsAskedAboutOnceSomebodyCan() async throws {
        let tab = try CodexAskingTab()
        tab.server.end(turn: "t1", with: [["type": "plan", "text": "# Do it"]])
        tab.goes(.idle)
        _ = try await tab.ask()
        tab.asks.setAnswerable(false)
        tab.told.appeared.first?.delivery.release()
        tab.asks.setAnswerable(true)
        #expect(try await tab.ask(1).content == .plan(PendingAsk.Text("# Do it")))
    }

    // MARK: - The user's text

    @Test func aTextLeftInTheWindowKeepsItUntilItIsSent() async throws {
        let tab = try CodexAskingTab()
        tab.type()
        let ask = try await ask(5, by: subagent, in: tab)
        #expect(await tab.give(.deny, to: ask))
        #expect(await tab.isLeftAlone())
        let courier = "A note of Drakkar"
        tab.asks.window(ofPane: tab.pane)?.hands(courier)
        try tab.prompt(courier)
        #expect(await tab.isLeftAlone())
        try tab.prompt("What was there before")
        #expect(await tab.isAskedForWindow())
    }

    @Test func whoWritesAfterTheAnswerClosedTheQuestion() async throws {
        let tab = try await CodexAskingTab.withAnsweredSubagent()
        tab.type()
        rests(subagent, in: tab)
        #expect(await tab.isLeftAlone())
        try tab.prompt("Go on")
        #expect(await tab.isLeftAlone())
        #expect(await eventually { tab.server.openConnections == 0 })
    }

    @Test func aWindowThatWasThereBeforeTheHostMayHoldAText() async throws {
        let tab = try CodexAskingTab(wasThere: true)
        let ask = try await ask(5, by: subagent, in: tab)
        #expect(await tab.give(.deny, to: ask))
        #expect(await tab.isLeftAlone())
    }

    enum Meanwhile: CaseIterable, Sendable { case text, question, subagent }

    @Test(arguments: Meanwhile.allCases)
    func whatComesBeforeTheTabTookTheRequestTakesItBack(_ meanwhile: Meanwhile) async throws {
        let tab = try await CodexAskingTab.withAnsweredSubagent()
        rests(subagent, in: tab)
        #expect(await tab.isAskedForWindow())
        switch meanwhile {
        case .text: tab.type()
        case .question: _ = try await ask(6, by: other, in: tab)
        case .subagent:
            goesOn(other, in: tab)
            try tab.hook("SubagentStart", ["agent_id": .string(other)])
        }
        #expect(tab.askedForWindow == nil)
        #expect(await tab.isLeftAlone())
        guard meanwhile != .text else { return }
        rests(other, in: tab)
        #expect(await tab.isAskedForWindow())
    }
}

struct CodexWindowTextTests {
    private let start = ContinuousClock().now

    private func room(after steps: (inout CodexWindowText, ContinuousClock.Instant) -> Void, at seconds: Double)
        -> CodexWindowText.Room
    {
        var text = CodexWindowText()
        steps(&text, start)
        return text.room(at: start + .seconds(seconds))
    }

    @Test func aPromptSentAtOnceLeavesNothing() {
        let left = room(
            after: { text, now in
                text.typed(at: now)
                text.runs(at: now)
                text.sent(at: now)
            },
            at: 0
        )
        #expect(left == .free)
    }

    /// Of two messages kept until the turn is over, the hook of the first comes while the second still waits.
    @Test func aTextTypedIntoATurnMayBeKeptUntilTheAgentRests() {
        func keeps(_ text: inout CodexWindowText, _ now: ContinuousClock.Instant) {
            text.runs(at: now)
            text.typed(at: now)
            text.rests(at: now + .seconds(5))
            text.sent(at: now + .seconds(5.1))
        }
        #expect(room(after: keeps, at: 6) == .taken)
        let rested = { (text: inout CodexWindowText, now: ContinuousClock.Instant) in
            keeps(&text, now)
            text.rests(at: now + .seconds(8))
        }
        #expect(room(after: rested, at: 8.25) == .after(.seconds(0.75)))
        #expect(room(after: rested, at: 9) == .free)
        let another = { (text: inout CodexWindowText, now: ContinuousClock.Instant) in
            rested(&text, now)
            text.sent(at: now + .seconds(20))
        }
        #expect(room(after: another, at: 21) == .free)
    }

    @Test func anInterruptedTurnPutsKeptMessagesBack() {
        let left = room(
            after: { text, now in
                text.runs(at: now)
                text.typed(at: now)
                text.sent(at: now)
                text.interrupted()
                text.rests(at: now)
            },
            at: 60
        )
        #expect(left == .taken)
    }
}
