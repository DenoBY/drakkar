import DrakkarModel
import Foundation
import Testing

@Suite("An agent's turn from the facts about it")
struct AgentTurnTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ kind: AgentEvent.Kind, subagent: String? = nil, session: String = "s1", at seconds: Double = 0)
        -> AgentEvent
    {
        AgentEvent(
            agent: .impliedAgent,
            paneID: "p1",
            sessionID: session,
            subagentID: subagent,
            receivedAt: now.addingTimeInterval(seconds),
            kind: kind
        )
    }

    private func applied(_ events: [AgentEvent], to turn: AgentTurn = AgentTurn()) -> AgentTurn {
        var turn = turn
        for event in events { turn.apply(event, ask: nil, limitResetsAt: nil, now: now) }
        return turn
    }

    @Test("A turn that ends while a subagent runs waits for it; its end and no wake make it done")
    func waitsForSubagent() {
        var turn = applied([
            event(.promptSubmitted(by: .user, title: nil)),
            event(.subagentStarted, subagent: "a1", at: 1),
            event(.turnEnded(lastMessage: "Started.", work: BackgroundWork(agents: ["a1"])), at: 2),
        ])
        #expect(turn.status == .waiting(agents: 1))
        #expect(turn.lastTurnEnd?.message == "Started.")
        turn.apply(
            event(.subagentEnded(work: nil, maybeInCopy: false), subagent: "a1", at: 3),
            ask: nil,
            limitResetsAt: nil,
            now: now
        )
        #expect(turn.status == .waiting(agents: 0))
        turn.finishWaiting(now: now.addingTimeInterval(10))
        #expect(turn.status == .done)
        #expect(turn.statusSetAt == now.addingTimeInterval(10))
    }

    @Test func aSubagentAnsweredElsewhereGoesOnBeforeAnyEventOfIt() {
        let waiting = applied([
            event(.promptSubmitted(by: .user, title: nil)),
            event(.subagentStarted, subagent: "a1", at: 1),
            event(.turnEnded(lastMessage: "Started.", work: BackgroundWork(agents: ["a1"])), at: 2),
        ])
        var turn = applied([event(.needsUser(activity: "Bash", ask: nil), subagent: "a1", at: 3)], to: waiting)
        let another = turn.take(.subagentAnswered("a2"), now: now)
        #expect(!another && turn.status == .needsYou)
        let asker = turn.take(.subagentAnswered("a1"), now: now)
        #expect(asker && turn.status == .waiting(agents: 1))
        let again = turn.take(.subagentAnswered("a1"), now: now)
        #expect(!again)
    }

    @Test func anAgentAnsweredElsewhereGoesOnUnlessItAskedAgainSince() {
        let asked = applied([
            event(.promptSubmitted(by: .user, title: nil)),
            event(.needsUser(activity: "Bash", ask: nil), at: 3),
        ])
        var late = asked
        let tookLate = late.take(.askAnswered(at: now.addingTimeInterval(2)), now: now)
        #expect(!tookLate && late.status == .needsYou)
        var turn = asked
        let answered = turn.take(.askAnswered(at: now.addingTimeInterval(5)), now: now)
        #expect(answered && turn.status == .working && turn.ask == nil)
        let beforeTheAnswer = AgentPresence(
            pid: 1,
            sessionID: "s1",
            status: .waiting,
            statusUpdatedAt: now.addingTimeInterval(4)
        )
        turn.adopt(beforeTheAnswer)
        #expect(turn.status == .working)
    }

    @Test(arguments: [true, false])
    func anAgentAnsweredBesideItsSubagentGoesOnOnceBothAre(isAgentFirst: Bool) {
        var turn = applied([
            event(.promptSubmitted(by: .user, title: nil)),
            event(.needsUser(activity: "Bash", ask: nil), at: 3),
            event(.needsUser(activity: "Edit", ask: nil), subagent: "a1", at: 4),
        ])
        let answers: [AgentTurnFact] = [.askAnswered(at: now.addingTimeInterval(5)), .subagentAnswered("a1")]
        for answer in isAgentFirst ? answers : answers.reversed() {
            #expect(turn.status == .needsYou)
            turn.take(answer, now: now.addingTimeInterval(5))
        }
        #expect(turn.status == .working && turn.ask == nil)
    }

    @Test("A start that asks the user needs them until it is answered, then goes on starting")
    func startAsks() {
        var turn = AgentTurn()
        turn.take(.startAsks("Trust?"), now: now)
        #expect(turn == AgentTurn())
        turn.launch(withPrompt: true)
        turn.take(.startAsks("Trust?"), now: now)
        #expect(turn.ownStatus == .needsYou && turn.isStarting)
        #expect(turn.ask?.line == "Asks you · Trust?")
        turn.take(.startAsks(nil), now: now)
        #expect(turn.ownStatus == .working && turn.ask == nil)
        turn.take(.startAsks("Trust?"), now: now)
        turn.noteExit(code: 130, now: now)
        #expect(turn.ownStatus == .exited(code: 130) && turn.ask == nil && turn.startQuestion == nil)
    }

    @Test("A launch with its prompt starts past its session start, until the prompt")
    func startsUntilPrompt() {
        var turn = AgentTurn()
        turn.launch(withPrompt: true)
        turn = applied([event(.sessionStarted(reason: .startup, title: nil))], to: turn)
        #expect(turn.isStarting)
        #expect(turn.ownStatus == .working)
        turn = applied([event(.promptSubmitted(by: .user, title: nil), at: 1)], to: turn)
        #expect(!turn.isStarting)
        #expect(turn.sessionID == "s1")
    }

    @Test("An agent that picks its session itself has none until its first event; a late one of the past is dropped")
    func sessionToldByTheAgent() {
        var turn = applied([event(.promptSubmitted(by: .user, title: nil))])
        turn.launch(withPrompt: false, session: nil)
        #expect(turn.sessionID == nil)
        #expect(!turn.owns(event(.turnEnded(lastMessage: "Late.", work: nil))))
        #expect(!turn.owns(event(.sessionEnded(reason: .exit))))
        let first = event(.sessionStarted(reason: .startup, title: nil), session: "s2", at: 1)
        #expect(turn.owns(first))
        turn = applied([first], to: turn)
        #expect(turn.sessionID == "s2")
        #expect(!turn.owns(event(.working(activity: nil), session: "s1", at: 2)))
    }

    @Test("The conversation that left a pane may be resumed there")
    func pastSessionResumed() {
        var turn = applied([event(.promptSubmitted(by: .user, title: nil))])
        turn.leaveShell()
        #expect(!turn.owns(event(.working(activity: nil))))
        #expect(turn.owns(event(.sessionStarted(reason: .resume, title: nil))))
    }

    @Test("The registry's idle after a working event takes over only when it is newer than that event")
    func registryAdopt() {
        var turn = applied([event(.promptSubmitted(by: .user, title: nil), at: 5)])
        turn.adopt(AgentPresence(pid: 1, sessionID: "s1", status: .idle, statusUpdatedAt: now.addingTimeInterval(4)))
        #expect(turn.status == .working)
        turn.adopt(AgentPresence(pid: 1, sessionID: "s1", status: .idle, statusUpdatedAt: now.addingTimeInterval(6)))
        #expect(turn.status == .idle)
    }

    @Test("A task of its own past its deadline is over: the agent waits to wake with it, then is done")
    func deadline() {
        let task = RunningTask(kind: .monitor, deadline: now.addingTimeInterval(30))
        var turn = applied([
            event(.promptSubmitted(by: .user, title: nil)),
            event(.turnEnded(lastMessage: nil, work: BackgroundWork(tasks: ["m1": task])), at: 1),
        ])
        #expect(turn.status == .waiting(agents: 0, tasks: BackgroundTaskCounts(monitors: 1)))
        #expect(turn.expireTasks(at: now.addingTimeInterval(29)).isEmpty)
        #expect(turn.expireTasks(at: now.addingTimeInterval(30)) == ["m1"])
        #expect(turn.status == .waiting(agents: 0))
        turn.finishWaiting(now: now.addingTimeInterval(40))
        #expect(turn.status == .done)
    }

    @Test("A clean exit shows idle, another code its exit; another session's events are not the agent's")
    func exitAndOwnership() {
        var turn = applied([event(.promptSubmitted(by: .user, title: nil))])
        #expect(!turn.owns(event(.working(activity: nil), session: "s2")))
        #expect(turn.owns(event(.sessionStarted(reason: .clear, title: nil), session: "s2")))
        turn.noteExit(code: 0, now: now)
        #expect(turn.ownStatus == .idle)
        turn.noteExit(code: 1, now: now)
        #expect(turn.ownStatus == .exited(code: 1))
    }

    @Test("A wait's fact that a later event outran changes nothing; one that holds ends the wait")
    func staleFacts() {
        var turn = applied([
            event(.promptSubmitted(by: .user, title: nil)),
            event(.subagentStarted, subagent: "a1", at: 1),
            event(.turnEnded(lastMessage: nil, work: BackgroundWork(agents: ["a1"])), at: 2),
            event(.subagentEnded(work: nil, maybeInCopy: false), subagent: "a1", at: 3),
        ])
        let since = turn.hookStatusDate
        turn.apply(event(.promptSubmitted(by: .wake, title: nil), at: 4), ask: nil, limitResetsAt: nil, now: now)
        let lapsed = turn.take(.wakeLapsed(since: since), now: now)
        #expect(!lapsed)
        #expect(turn.status == .working)
        turn.apply(event(.turnEnded(lastMessage: nil, work: nil), at: 5), ask: nil, limitResetsAt: nil, now: now)
        #expect(turn.status == .done)
        let limitEnded = turn.take(.limitEnded, now: now)
        #expect(!limitEnded)
    }

    @Test("The registry's idle of a busy agent waits for a settle, which only its own wait ends")
    func registrySettle() {
        var turn = applied([event(.promptSubmitted(by: .user, title: nil), at: 5)])
        let settle = UUID()
        let idle = AgentPresence(pid: 1, sessionID: "s1", status: .idle, statusUpdatedAt: now.addingTimeInterval(6))
        let adopted = turn.take(.registry(idle, settle: settle), now: now)
        #expect(adopted)
        #expect(turn.status == .idle)
        #expect(turn.idleSettle == settle)
        let another = turn.take(.idleSettled(UUID()), now: now)
        #expect(!another)
        let settled = turn.take(.idleSettled(settle), now: now)
        #expect(settled)
        #expect(turn.idleSettle == nil)
    }
}
