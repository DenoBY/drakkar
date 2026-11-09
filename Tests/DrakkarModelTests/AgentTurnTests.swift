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
            agent: .defaultAgent,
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
}
