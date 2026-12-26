import DrakkarModel
import Foundation
import Testing

@Suite("What the workspaces an agent created hold of its turn")
struct AgentHoldTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ kind: AgentEvent.Kind, at seconds: Double = 0) -> AgentEvent {
        AgentEvent(
            agent: .impliedAgent,
            paneID: "p1",
            sessionID: "s1",
            receivedAt: now.addingTimeInterval(seconds),
            kind: kind
        )
    }

    /// An agent that created a workspace and ended its turn: its end of turn waits for the report.
    private func ended() -> AgentTurn {
        var turn = AgentTurn()
        for event in [
            event(.promptSubmitted(by: .user, title: nil)),
            event(.turnEnded(lastMessage: "Created ws-1.", work: nil), at: 1),
        ] {
            turn.apply(event, ask: nil, limitResetsAt: nil, now: now)
            turn.followHold(event, now: now)
        }
        return turn
    }

    private func held(_ keys: Set<String>) -> ChildHolds {
        ChildHolds(workspaces: keys.count, names: keys.sorted(), holding: keys)
    }

    @Test("A workspace holds an agent whose end of turn waits for its report, and its release makes the agent done")
    func holdsAndReleases() {
        var turn = ended()
        #expect(turn.hold.wakeOpen)
        let change1 = turn.takeChildren(held(["root/ws-1"]), now: now)
        #expect(change1 == .heldAgain)
        #expect(turn.displayStatus == .waiting(agents: 0, workspaces: 1))
        #expect(turn.hold.names == ["root/ws-1"])
        let change2 = turn.takeChildren(.none, now: now)
        #expect(change2 == .released(outcome: .done))
        #expect(turn.displayStatus == .done)
        #expect(turn.hold.heldInWait.isEmpty)
    }

    @Test("A workspace that held the agent and failed ends its turn in error; the next prompt clears it")
    func failedChildEndsInError() {
        var turn = ended()
        _ = turn.takeChildren(held(["root/ws-1"]), now: now)
        let change1 = turn.takeChildren(ChildHolds(failed: ["root/ws-1"]), now: now)
        #expect(change1 == .released(outcome: .error))
        #expect(turn.status == .error)
        let prompt = event(.promptSubmitted(by: .user, title: nil), at: 5)
        turn.apply(prompt, ask: nil, limitResetsAt: nil, now: now)
        turn.followHold(prompt, now: now)
        #expect(!turn.hold.childFailedInTurn)
        #expect(turn.hold.userPromptedAt == now)
    }

    @Test("A failure of a workspace that never held the agent in this wait is not its own")
    func failureOutsideTheWait() {
        var turn = ended()
        _ = turn.takeChildren(held(["root/ws-1"]), now: now)
        let change1 = turn.takeChildren(ChildHolds(failed: ["root/ws-2"]), now: now)
        #expect(change1 == .released(outcome: .done))
    }

    @Test("A workspace at the usage limit ends the turn at that limit, unless its time passed")
    func limitedChild() {
        let later = UsageLimit(resetsAt: now.addingTimeInterval(3600))
        var turn = ended()
        _ = turn.takeChildren(held(["root/ws-1"]), now: now)
        let change1 = turn.takeChildren(ChildHolds(limited: ["root/ws-1": later]), now: now)
        #expect(change1 == .released(outcome: .limit))
        #expect(turn.status == later.status)

        var past = ended()
        _ = past.takeChildren(held(["root/ws-1"]), now: now)
        let passed = ChildHolds(limited: ["root/ws-1": UsageLimit(resetsAt: now.addingTimeInterval(-1))])
        let change2 = past.takeChildren(passed, now: now)
        #expect(change2 == .released(outcome: .done))
    }

    @Test("Reports on their way keep the agent waiting through the release until its wake; a lapsed wake lets it go")
    func awaitedWake() {
        var turn = ended()
        _ = turn.takeChildren(held(["root/ws-1"]), now: now)
        let id = UUID()
        let took1 = turn.take(.reportsSent(id), now: now)
        #expect(took1)
        #expect(!turn.hold.wakeOpen)
        let change2 = turn.takeChildren(ChildHolds(failed: ["root/ws-1"]), now: now)
        #expect(change2 == .none)
        #expect(turn.displayStatus == .waiting(agents: 0, workspaces: 1))
        #expect(turn.hold.childFailedInTurn)
        let took3 = turn.take(.reportWakeLapsed(UUID()), now: now)
        #expect(!took3)
        let took4 = turn.take(.reportWakeLapsed(id), now: now)
        #expect(took4)
        #expect(turn.hold.wakeLapsed)
        let change5 = turn.takeChildren(.none, now: now)
        #expect(change5 == .released(outcome: .error))
    }

    @Test("A wait for reports that ends with nothing while workspaces still hold the agent keeps it held")
    func waitEndsWithNothing() {
        var turn = ended()
        let took1 = turn.take(.reportWaitOpened, now: now)
        #expect(took1)
        _ = turn.takeChildren(held(["root/ws-1"]), now: now)
        let took2 = turn.take(.reportWaitEnded, now: now)
        #expect(took2)
        #expect(!turn.hold.wakeOpen)
        #expect(turn.hold.wakeLapsed)
        #expect(turn.displayStatus == .waiting(agents: 0, workspaces: 1))
        // The prompt that wakes it ends what lapsed.
        let wake = event(.promptSubmitted(by: .wake, title: nil), at: 9)
        turn.apply(wake, ask: nil, limitResetsAt: nil, now: now)
        turn.followHold(wake, now: now)
        #expect(!turn.hold.wakesForReports)
        #expect(turn.displayStatus == .working)
    }

    @Test("Workspaces do not hold an agent their reports cannot wake, such as one whose process ended")
    func exitClosesTheWake() {
        var turn = ended()
        turn.noteExit(code: 1, now: now)
        _ = turn.takeChildren(held(["root/ws-1"]), now: now)
        #expect(turn.hold.workspaces == 1)
        #expect(turn.displayStatus == .exited(code: 1))
    }

    @Test("The facts about the workspaces an agent created go over the wire as they are")
    func factsRoundTrip() throws {
        let facts: [AgentTurnFact] = [
            .children(
                ChildHolds(
                    workspaces: 1,
                    names: ["ws-1"],
                    holding: ["r/ws-1"],
                    limited: ["r/ws-2": UsageLimit(resetsAt: now)]
                )
            ),
            .reportWaitOpened, .reportWaitEnded, .reportWakeClosed, .reportsSent(UUID()), .messagesSent(UUID()),
            .reportWakeLapsed(UUID()),
        ]
        for fact in facts {
            let decoded = try JSONDecoder().decode(AgentTurnFact.self, from: JSONEncoder().encode(fact))
            #expect(decoded == fact)
        }
    }

    @Test("Only a wake with reports is no news of its own; one with another agent's message is")
    func wakeWithMessages() {
        var turn = ended()
        turn.take(.messagesSent(UUID()), now: now)
        #expect(turn.hold.awaitedWake != nil && !turn.hold.wakesWithReports)
        turn.take(.reportsSent(UUID()), now: now)
        #expect(turn.hold.wakesWithReports)
    }

    @Test("The Delete an agent deferred to the end of its turn runs once the turn is over, and drops at an error")
    func deferredDeleteFollowsTheEndOfTheTurn() {
        var turn = ended()
        let stop = event(.turnEnded(lastMessage: "Merged.", work: nil), at: 1)
        #expect(turn.deferredDeleteStep(after: stop, outcome: .done) == .runs)
        // A failed workspace made that end an error: the task is not finished.
        #expect(turn.deferredDeleteStep(after: stop, outcome: .error) == .drops)
        // The agent waits for the workspaces it created: their release ends the turn.
        _ = turn.takeChildren(held(["root/ws-1"]), now: now)
        #expect(turn.deferredDeleteStep(after: stop, outcome: .goesOn) == .waits)
        let release = turn.taking(.children(.none), now: now)
        #expect(release.hold == .released(outcome: .done))
        #expect(DeferredDeleteStep.after(release.hold) == .runs)
        #expect(DeferredDeleteStep.after(.released(outcome: .error)) == .drops)
        #expect(DeferredDeleteStep.after(.released(outcome: nil)) == .waits)
        // The user's prompt and the end of the session end the turn otherwise.
        let prompt = event(.promptSubmitted(by: .user, title: nil), at: 2)
        #expect(turn.deferredDeleteStep(after: prompt, outcome: .goesOn) == .drops)
        let end = event(.sessionEnded(reason: .exit), at: 2)
        #expect(turn.deferredDeleteStep(after: end, outcome: .goesOn) == .drops)
        // A subagent's end is not the agent's.
        var subagents = stop
        subagents.subagentID = "a1"
        #expect(turn.deferredDeleteStep(after: subagents, outcome: .done) == .waits)
    }

    @Test("Background work the agent waits for keeps its deferred Delete until a check finds the work over")
    func deferredDeleteWaitsForBackgroundWork() {
        var turn = AgentTurn()
        let stop = event(.turnEnded(lastMessage: "Started a subagent.", work: BackgroundWork(agents: ["a1"])), at: 1)
        for event in [event(.promptSubmitted(by: .user, title: nil)), stop] {
            turn.apply(event, ask: nil, limitResetsAt: nil, now: now)
            turn.followHold(event, now: now)
        }
        #expect(turn.background.hasWork)
        #expect(turn.deferredDeleteStep(after: stop, outcome: .goesOn) == .waits)
        #expect(turn.deferredDeleteStep(afterWait: .wakeLapsed(since: nil), outcome: .done) == .runs)
        #expect(turn.deferredDeleteStep(afterWait: .wakeLapsed(since: nil), outcome: .error) == .drops)
        // While workspaces it created hold it, their release ends the turn.
        _ = turn.takeChildren(held(["root/ws-1"]), now: now)
        #expect(turn.deferredDeleteStep(afterWait: .wakeLapsed(since: nil), outcome: .done) == .waits)
    }

    @Test("The Delete an agent deferred waits too when a notice of ended work is about to wake the agent")
    func deferredDeleteWaitsForTheWake() {
        var turn = AgentTurn()
        let work = BackgroundWork(agents: [], wakeExpected: true)
        let stop = event(.turnEnded(lastMessage: "Merged.", work: work), at: 1)
        for event in [event(.promptSubmitted(by: .user, title: nil)), stop] {
            turn.apply(event, ask: nil, limitResetsAt: nil, now: now)
            turn.followHold(event, now: now)
        }
        #expect(turn.deferredDeleteStep(after: stop, outcome: .goesOn) == .waits)
        #expect(turn.deferredDeleteStep(afterWait: .wakeLapsed(since: nil), outcome: .done) == .runs)
    }
}
