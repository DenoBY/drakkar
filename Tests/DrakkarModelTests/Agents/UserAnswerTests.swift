import Foundation
import Testing

@testable import DrakkarModel

@Suite("The answer to the user's prompt")
struct UserAnswerTests {
    private struct Agent {
        var turn = AgentTurn()
        private let now = Date(timeIntervalSince1970: 1_800_000_000)

        /// Takes the agent's own event and what it tells, as a host and a window do after each.
        @discardableResult
        mutating func take(_ kind: AgentEvent.Kind) -> AgentTurnNews {
            apply(kind, subagent: nil)
        }

        @discardableResult
        mutating func take(_ kind: AgentEvent.Kind, ofSubagent id: String) -> AgentTurnNews {
            apply(kind, subagent: id)
        }

        @discardableResult
        mutating func take(_ fact: AgentTurnFact) -> AgentTurnNews {
            turn.take(fact, now: now)
            return turn.takeNews()
        }

        private mutating func apply(_ kind: AgentEvent.Kind, subagent: String?) -> AgentTurnNews {
            let event = AgentEvent(agent: .claude, paneID: "p", sessionID: "s", subagentID: subagent, kind: kind)
            turn.apply(event, ask: nil, limitResetsAt: nil, now: now)
            return turn.takeNews()
        }
    }

    private static let prompt = AgentEvent.Kind.promptSubmitted(by: .user, title: nil)
    private static let wake = AgentEvent.Kind.promptSubmitted(by: .wake, title: nil)
    private static let answered = AgentTurnNews(answersUser: true)
    private static let nothing = AgentTurnNews()

    private static func stop(agents: Set<String> = [], tasks: [String: RunningTask] = [:], wakes: Bool = false)
        -> AgentEvent.Kind
    {
        .turnEnded(lastMessage: "Answer", work: BackgroundWork(agents: agents, tasks: tasks, wakeExpected: wakes))
    }

    @Test(
        "It is news whatever background work holds the agent, which goes on waiting",
        arguments: [BackgroundTaskKind.shell, .monitor, .cron, .workflow, .other]
    )
    func heldByTask(kind: BackgroundTaskKind) {
        var agent = Agent()
        agent.take(Self.prompt)
        #expect(agent.take(Self.stop(tasks: ["t": RunningTask(kind: kind)])) == Self.answered)
        #expect(agent.turn.displayStatus.isWaiting)
    }

    @Test("Each turn a subagent's report wakes ends with no news of the user's, until nothing holds the agent")
    func wakesAreNoAnswers() {
        var agent = Agent()
        agent.take(Self.prompt)
        #expect(agent.take(Self.stop(agents: ["a", "b"])) == Self.answered)
        #expect(agent.take(.subagentEnded(work: nil, maybeInCopy: false), ofSubagent: "a") == Self.nothing)
        #expect(agent.take(Self.wake) == Self.nothing)
        #expect(agent.take(Self.stop(agents: ["b"])) == Self.nothing)
        agent.take(.subagentEnded(work: nil, maybeInCopy: false), ofSubagent: "b")
        agent.take(Self.wake)
        #expect(agent.take(Self.stop()) == Self.nothing)
        #expect(agent.turn.displayStatus == .done)
    }

    @Test("Background work that ends with no new answer repeats the one told")
    func endOfTheWaitRepeats() {
        var agent = Agent()
        agent.take(Self.prompt)
        #expect(agent.take(Self.stop(agents: ["a"])) == Self.answered)
        agent.take(.subagentEnded(work: nil, maybeInCopy: false), ofSubagent: "a")
        let lapsed = agent.take(.wakeLapsed(since: agent.turn.hookStatusDate))
        #expect(lapsed == AgentTurnNews(repeatsAnswer: true))
        #expect(agent.turn.displayStatus == .done)
    }

    @Test("An agent about to wake with work that just ended tells its answer once it settles")
    func aboutToWake() {
        var agent = Agent()
        agent.take(Self.prompt)
        #expect(agent.take(Self.stop(wakes: true)) == Self.nothing)
        #expect(agent.take(Self.wake) == Self.nothing)
        #expect(agent.take(Self.stop(agents: ["a"])) == Self.answered)
    }

    @Test("An answer that comes under a subagent's question is told once the question is over")
    func underAQuestion() {
        var agent = Agent()
        agent.take(Self.prompt)
        agent.take(.subagentStarted, ofSubagent: "a")
        agent.take(.needsUser(activity: "Bash", ask: nil), ofSubagent: "a")
        #expect(agent.take(Self.stop(agents: ["a"])) == Self.nothing)
        #expect(agent.turn.displayStatus == .needsYou)
        #expect(agent.take(.working(activity: nil), ofSubagent: "a") == Self.answered)
    }

    @Test("A turn the user stopped has no answer: what wakes the agent later does not give it")
    func stoppedByTheUser() {
        var agent = Agent()
        agent.take(Self.prompt)
        agent.turn.status = .idle
        agent.take(Self.wake)
        #expect(agent.take(Self.stop(agents: ["a"])) == Self.nothing)
    }

    @Test("The first prompt of an agent another agent started is not the user's; the next one is")
    func startedByAnAgent() {
        var agent = Agent()
        agent.take(.launched(withPrompt: true, session: "s"))
        agent.turn.isLaunchedByAgent = true
        agent.take(Self.prompt)
        #expect(agent.take(Self.stop(agents: ["a"])) == Self.nothing)
        agent.take(Self.prompt)
        #expect(agent.take(Self.stop(agents: ["a"])) == Self.answered)
    }

    @Test("A failed turn and the agent's own limit are told by their status, though background work runs")
    func failureAndLimit() {
        var failed = Agent()
        failed.take(Self.prompt)
        let work = BackgroundWork(agents: ["a"])
        failed.take(.turnFailed(error: "server_error", details: nil, lastMessage: nil, work: work))
        #expect(failed.turn.displayStatus == .error)
        var limited = Agent()
        limited.take(Self.prompt)
        #expect(limited.take(.limitReached(lastMessage: nil, work: work)) == AgentTurnNews(reachedOwnLimit: true))
        #expect(limited.turn.displayStatus.isLimit)
    }

    @Test("Told, it stands through every wake that is not the user's, the last turn's end too")
    func standsThroughWakes() {
        var agent = Agent()
        agent.take(Self.prompt)
        #expect(!agent.turn.answerMayBeUnseen)
        agent.take(Self.stop(agents: ["a"]))
        #expect(agent.turn.answerMayBeUnseen)
        agent.take(Self.wake)
        #expect(agent.turn.displayStatus == .working)
        #expect(agent.turn.answerMayBeUnseen)
        agent.take(Self.stop())
        agent.take(Self.wake)
        #expect(agent.turn.answerMayBeUnseen)
    }

    @Test("Told by an agent nothing holds, it stands through a wake as well")
    func standsAfterDone() {
        var agent = Agent()
        agent.take(Self.prompt)
        #expect(agent.take(Self.stop()) == Self.answered)
        agent.take(Self.wake)
        #expect(agent.turn.answerMayBeUnseen)
    }

    @Test("The user's prompt, the end of the session and news that replaces it end its standing")
    func standsNoMore() {
        let ends: [AgentEvent.Kind] = [
            Self.prompt, .sessionEnded(reason: .exit), .needsUser(activity: nil, ask: nil),
            .turnFailed(error: "server_error", details: nil, lastMessage: nil, work: nil),
            .limitReached(lastMessage: nil, work: nil),
        ]
        for end in ends {
            var agent = Agent()
            agent.take(Self.prompt)
            agent.take(Self.stop(agents: ["a"]))
            agent.take(Self.wake)
            agent.take(end)
            #expect(!agent.turn.answerMayBeUnseen, "\(end)")
        }
    }
}
