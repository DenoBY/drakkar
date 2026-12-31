import Foundation
import Testing

@testable import DrakkarModel

private let session = "5c0d1e2f-3a4b-4c5d-8e6f-708192a3b4c5"

/// Hook inputs as Claude Code writes them, through the translator into one agent's turn, as the engine follows it.
private struct Session {
    private var translator = ClaudeHookTranslator()
    var turn = AgentTurn()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    mutating func post(_ json: String) throws {
        let hook = try ClaudeHookEvent(json: Data(json.utf8), agentID: "pane-1")
        guard let event = translator.translate(hook) else { return }
        turn.apply(event, ask: nil, limitResetsAt: nil, now: now)
    }

    /// The agent's program starts again on its session, as Drakkar relaunches it with `--resume` after a restart.
    mutating func relaunch() {
        turn.take(.launched(withPrompt: false, session: session), now: now)
    }

    mutating func take(_ fact: AgentTurnFact) {
        turn.take(fact, now: now)
    }
}

/// Hook inputs as Claude Code 2.1.310 writes them.
private enum Hook {
    private static let common = #""session_id":"\#(session)","transcript_path":"/tmp/s.jsonl","cwd":"/tmp/repo""#

    static func sessionStart(_ source: String) -> String {
        #"{"hook_event_name":"SessionStart",\#(common),"source":"\#(source)"}"#
    }

    static func prompt(_ text: String = "Refactor the logging") -> String {
        #"{"hook_event_name":"UserPromptSubmit",\#(common),"prompt":"\#(text)"}"#
    }

    /// The prompt Claude Code wakes the agent with when background agent `id` ended its turn.
    static func wakeUp(_ id: String, waitsOnItsOwnWork: Bool) -> String {
        let summary = waitsOnItsOwnWork ? "is waiting on its own background work" : "completed"
        return prompt(
            #"<task-notification>\n<task-id>\#(id)</task-id>\n<status>completed</status>\n"#
                + #"<summary>Agent \"Task \#(id)\" \#(summary)</summary>\n</task-notification>"#
        )
    }

    /// The agent's `PostToolUse` of the `Agent` call that sent subagent `id` to the background.
    static func launched(_ id: String) -> String {
        #"{"hook_event_name":"PostToolUse",\#(common),"tool_name":"Agent","tool_input":{"prompt":"Fix it"},"#
            + #""tool_response":{"status":"async_launched","agentId":"\#(id)"}}"#
    }

    static func subagentStart(_ id: String) -> String {
        #"{"hook_event_name":"SubagentStart",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose"}"#
    }

    /// The `PostToolUse` of a `Bash` call that runs `command` in the background as task `id`, by subagent `agent` or
    /// the agent.
    static func backgroundShell(_ id: String, by agent: String? = nil, command: String) -> String {
        let owner = agent.map { #""agent_id":"\#($0)","agent_type":"general-purpose","# } ?? ""
        return #"{"hook_event_name":"PostToolUse",\#(common),\#(owner)"tool_name":"Bash","#
            + #""tool_input":{"command":"\#(command)","run_in_background":true},"#
            + #""tool_response":{"stdout":"","stderr":"","backgroundTaskId":"\#(id)"}}"#
    }

    static func subagent(_ id: String) -> String {
        #"{"id":"\#(id)","type":"subagent","status":"running","description":"Task \#(id)","agent_type":"general-purpose"}"#
    }

    static func shell(_ id: String, _ command: String) -> String {
        #"{"id":"\#(id)","type":"shell","status":"running","description":"Task \#(id)","command":"\#(command)"}"#
    }

    /// The agent's `Stop` whose `background_tasks` is `tasks`; `nil` for one with no list.
    static func stop(_ tasks: [String]?) -> String {
        let list = tasks.map { #","background_tasks":[\#($0.joined(separator: ","))]"# } ?? ""
        return #"{"hook_event_name":"Stop",\#(common),"last_assistant_message":"Waiting."\#(list)}"#
    }

    /// The `PostToolUse` of subagent `id` for the call that gives its caller its final result.
    static func handback(_ id: String) -> String {
        #"{"hook_event_name":"PostToolUse",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose","#
            + #""tool_name":"SubagentHandback","tool_input":{"message":"Done."},"tool_response":{"success":true}}"#
    }

    static func subagentStop(_ id: String, tasks: [String]) -> String {
        #"{"hook_event_name":"SubagentStop",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose","#
            + #""background_tasks":[\#(tasks.joined(separator: ","))]}"#
    }
}

extension AgentTurn {
    fileprivate var counted: AgentStatus {
        .waiting(agents: background.countedAgents.count, tasks: background.countedTaskCounts)
    }
}

@Suite("Background work holds an agent's turn")
struct BackgroundWorkTurnTests {
    @Test("A Stop while a background agent runs waits for it: busy, not done")
    func runningAgentAtStop() throws {
        var agent = Session()
        try agent.post(Hook.sessionStart("startup"))
        try agent.post(Hook.prompt())
        try agent.post(Hook.launched("a1"))
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.stop([Hook.subagent("a1")]))
        #expect(agent.turn.status == .waiting(agents: 1))
        #expect(agent.turn.displayStatus.isBusy)
    }

    @Test("The background agent's end wakes the agent; its Stop with nothing listed is done")
    func agentCompletes() throws {
        var agent = Session()
        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.stop([Hook.subagent("a1")]))
        try agent.post(Hook.subagentStop("a1", tasks: [Hook.subagent("a1")]))
        #expect(agent.turn.status == .waiting(agents: 0))
        try agent.post(Hook.wakeUp("a1", waitsOnItsOwnWork: false))
        #expect(agent.turn.status == .working)
        try agent.post(Hook.stop([]))
        #expect(agent.turn.status == .done)
    }

    @Test("A Stop while a background shell of the agent's own runs waits for it: waiting · 1 shell")
    func ownShell() throws {
        var agent = Session()
        try agent.post(Hook.prompt())
        try agent.post(Hook.backgroundShell("b1", command: "swift test"))
        try agent.post(Hook.stop([Hook.shell("b1", "swift test")]))
        #expect(agent.turn.status == .waiting(agents: 0, tasks: BackgroundTaskCounts(shells: 1)))
        #expect(agent.turn.displayStatus.isBusy)
    }

    @Test("A Stop with only an endless shell left is done, on this turn and the next; another shell still holds")
    func endlessShell() throws {
        let awake = Hook.shell("b1", "caffeinate -d -i -s")
        var agent = Session()
        try agent.post(Hook.prompt())
        try agent.post(Hook.backgroundShell("b1", command: "caffeinate -d -i -s"))
        try agent.post(Hook.stop([awake]))
        #expect(agent.turn.status == .done)
        #expect(!agent.turn.displayStatus.isBusy)

        try agent.post(Hook.prompt())
        try agent.post(Hook.stop([awake, Hook.shell("b2", "swift test")]))
        #expect(agent.turn.status == .waiting(agents: 0, tasks: BackgroundTaskCounts(shells: 1)))
        try agent.post(Hook.prompt())
        try agent.post(Hook.stop([awake]))
        #expect(agent.turn.status == .done)
    }

    @Test("An endless shell of a background agent holds until that agent hands back its result")
    func endlessShellOfSubagent() throws {
        let awake = Hook.shell("b1", "tail -f app.log")
        var agent = Session()
        try agent.post(Hook.prompt())
        try agent.post(Hook.launched("a1"))
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.backgroundShell("b1", by: "a1", command: "tail -f app.log"))
        try agent.post(Hook.subagentStop("a1", tasks: [Hook.subagent("a1"), awake]))
        try agent.post(Hook.stop([awake]))
        #expect(agent.turn.status == .waiting(agents: 1))
    }

    @Test("An endless shell of the agent's own holds nothing; a monitor of the same command does")
    func endlessWorkHolds() {
        func work(_ kind: BackgroundTaskKind, owner: String? = nil) -> BackgroundWork {
            BackgroundWork(tasks: ["b1": RunningTask(kind: kind, command: "tail -f app.log", owner: owner)])
        }
        #expect(!work(.shell).holds)
        #expect(work(.shell, owner: "a1").holds)
        #expect(work(.monitor).holds)
    }

    @Test("A background agent waiting on its own shell holds the agent, though that shell listens like a server")
    func subagentShellThatListens() throws {
        var agent = Session()
        let shell = Hook.shell("b1", "Scripts/scenarios.sh agent-status")
        try agent.post(Hook.prompt())
        try agent.post(Hook.launched("a1"))
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.backgroundShell("b1", by: "a1", command: "Scripts/scenarios.sh agent-status"))
        try agent.post(Hook.subagentStop("a1", tasks: [Hook.subagent("a1"), shell]))
        try agent.post(Hook.wakeUp("a1", waitsOnItsOwnWork: true))
        // Claude Code leaves the subagent out of the list while it waits for its shell.
        try agent.post(Hook.stop([shell]))
        #expect(agent.turn.status == .waiting(agents: 1))
        #expect(agent.turn.background.shellsToProbe(at: .now, within: .seconds(60)).isEmpty)

        // A check found a process under the shell listening quietly, as the scenarios' stand-in dev server does.
        agent.take(.serversFound(["b1"]))
        #expect(agent.turn.status == .waiting(agents: 1))

        // The shell ends: Claude Code starts the subagent again, it reports, and the agent ends its turn.
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.subagentStop("a1", tasks: [Hook.subagent("a1")]))
        try agent.post(Hook.wakeUp("a1", waitsOnItsOwnWork: false))
        try agent.post(Hook.stop([]))
        #expect(agent.turn.status == .done)
    }

    @Test("A background agent that handed back its result does not hold the agent with a shell it left running")
    func handedBackWithForgottenShell() throws {
        var agent = Session()
        let loop = Hook.shell("b1", "until ! pgrep -f scenarios.sh; do sleep 3; done")
        try agent.post(Hook.prompt())
        try agent.post(Hook.launched("a1"))
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.backgroundShell("b1", by: "a1", command: "until ! pgrep -f scenarios.sh; do sleep 3; done"))
        try agent.post(Hook.stop([Hook.subagent("a1"), loop]))
        #expect(agent.turn.status == .waiting(agents: 1))

        try agent.post(Hook.handback("a1"))
        try agent.post(Hook.subagentStop("a1", tasks: [Hook.subagent("a1"), loop]))
        try agent.post(Hook.wakeUp("a1", waitsOnItsOwnWork: true))
        try agent.post(Hook.stop([Hook.subagent("a1"), loop]))
        #expect(agent.turn.status == .done)
        #expect(!agent.turn.displayStatus.isBusy)
    }

    @Test("A background agent that handed back its result holds again from its next event while the agent waits")
    func handedBackGoesOn() throws {
        var agent = Session()
        let shell = Hook.shell("b1", "swift test")
        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.subagentStart("a2"))
        try agent.post(Hook.backgroundShell("b1", by: "a1", command: "swift test"))
        try agent.post(Hook.handback("a1"))
        try agent.post(Hook.subagentStop("a1", tasks: [Hook.subagent("a2"), shell]))
        try agent.post(Hook.stop([Hook.subagent("a2"), shell]))
        #expect(agent.turn.status == .waiting(agents: 1))

        try agent.post(
            #"{"hook_event_name":"PreToolUse","session_id":"\#(session)","cwd":"/tmp/repo","agent_id":"a1","#
                + #""tool_name":"Bash","tool_input":{"command":"cat out.txt"}}"#
        )
        #expect(agent.turn.status == .waiting(agents: 2))
    }

    @Test("A background agent that handed back its result and wakes again holds the agent until it ends")
    func handedBackWakesAgain() throws {
        var agent = Session()
        let shell = Hook.shell("b1", "swift test")
        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.backgroundShell("b1", by: "a1", command: "swift test"))
        try agent.post(Hook.handback("a1"))
        try agent.post(Hook.subagentStop("a1", tasks: [shell]))
        try agent.post(Hook.stop([shell]))
        #expect(agent.turn.status == .done)

        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.stop([Hook.subagent("a1")]))
        #expect(agent.turn.status == .waiting(agents: 1))
    }

    @Test("Background work from before a resume does not hold the resumed session: its process ended with Drakkar")
    func resumedSession() throws {
        var agent = Session()
        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.backgroundShell("b1", command: "swift test"))
        try agent.post(Hook.stop([Hook.subagent("a1"), Hook.shell("b1", "swift test")]))
        #expect(agent.turn.status == .waiting(agents: 1, tasks: BackgroundTaskCounts(shells: 1)))

        // Drakkar restarted: the old process and its background work are gone, and `claude --resume` runs anew.
        agent.relaunch()
        try agent.post(Hook.sessionStart("resume"))
        #expect(agent.turn.background.workingAgents.isEmpty)
        #expect(!agent.turn.background.hasWork)
        try agent.post(Hook.prompt("Go on"))
        // A Stop with no list has nothing of the old process to keep waiting for.
        try agent.post(Hook.stop(nil))
        #expect(agent.turn.status == .done)

        // The old subagent's late end, if one ever came, changes nothing.
        try agent.post(Hook.subagentStop("a1", tasks: []))
        #expect(agent.turn.status == .done)
    }

    private func working() throws -> Session {
        var agent = Session()
        try agent.post(Hook.prompt())
        for id in ["a1", "a2"] {
            try agent.post(Hook.launched(id))
            try agent.post(Hook.subagentStart(id))
        }
        try agent.post(Hook.stop([Hook.subagent("a1"), Hook.subagent("a2"), Hook.shell("b1", "swift test")]))
        #expect(agent.turn.status == agent.turn.counted)
        try agent.post(Hook.prompt("What is left?"))
        #expect(agent.turn.status == .working)
        return agent
    }

    @Test("What runs as the user's prompt comes is counted while the agent works, until it ends")
    func countedPastPrompt() throws {
        var agent = try working()
        #expect(agent.turn.counted == .waiting(agents: 2, tasks: BackgroundTaskCounts(shells: 1)))
        #expect(!agent.turn.background.hasWork)
        try agent.post(Hook.subagentStop("a1", tasks: [Hook.subagent("a2"), Hook.shell("b1", "swift test")]))
        #expect(agent.turn.counted == .waiting(agents: 1, tasks: BackgroundTaskCounts(shells: 1)))
        try agent.post(Hook.prompt("And now?"))
        #expect(agent.turn.counted == .waiting(agents: 1, tasks: BackgroundTaskCounts(shells: 1)))
        try agent.post(Hook.stop(nil))
        #expect(agent.turn.status == .done)
        #expect(agent.turn.counted == .waiting(agents: 0))
    }

    @Test("A subagent the agent waited for in its turn is not counted after an Esc, which tells nothing of it")
    func interruptedSubagentIsNotCounted() throws {
        var agent = Session()
        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        #expect(agent.turn.counted == .waiting(agents: 1))
        try agent.post(Hook.prompt("Do it yourself"))
        #expect(agent.turn.counted == .waiting(agents: 0))
    }

    @Test("A shell whose end wakes the agent is counted no more; a monitor that woke it with a line is")
    func finishedShellIsNotCounted() throws {
        var agent = Session()
        try agent.post(Hook.prompt())
        try agent.post(Hook.stop([Hook.shell("b1", "swift test"), Hook.shell("b2", "make")]))
        try agent.post(Hook.prompt(#"<task-notification>\n<task-id>b2</task-id>\n<event>one</event>"#))
        #expect(agent.turn.counted == .waiting(agents: 0, tasks: BackgroundTaskCounts(shells: 2)))
        try agent.post(Hook.wakeUp("b1", waitsOnItsOwnWork: false))
        #expect(agent.turn.status == .working)
        #expect(agent.turn.counted == .waiting(agents: 0, tasks: BackgroundTaskCounts(shells: 1)))
    }

    @Test("Servers, endless shells and the tasks of subagents are not told apart from what is waited for")
    func standingLeavesOutWhatIsNotWaitedFor() throws {
        var agent = Session()
        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.backgroundShell("b1", by: "a1", command: "swift test"))
        let shells = [
            Hook.shell("b1", "swift test"), Hook.shell("b2", "npm run dev"), Hook.shell("b3", "caffeinate -di"),
            Hook.shell("b4", "make"),
        ]
        try agent.post(Hook.stop([Hook.subagent("a1")] + shells))
        agent.take(.serversFound(["b2"]))
        let standing = agent.turn.background.standing
        #expect(standing.agents == ["a1"])
        #expect(standing.tasks == ["b4": RunningTask(kind: .shell)])
        #expect(standing.servers == ["b2"])
    }

    @Test("A turn that took the standing work goes on as the one it was told of", arguments: [false, true])
    func standingGoesOn(listsAtEnd: Bool) throws {
        var agent = try working()
        var late = agent
        late.turn.background = AgentBackground()
        late.turn.background.take(agent.turn.background.standing)
        #expect(late.turn.counted == agent.turn.counted)
        let ends = [
            Hook.subagentStop("a1", tasks: [Hook.subagent("a2"), Hook.shell("b1", "swift test")]),
            Hook.prompt("And now?"), Hook.stop(listsAtEnd ? [Hook.subagent("a2")] : nil),
        ]
        for end in ends {
            try agent.post(end)
            try late.post(end)
            #expect(late.turn.counted == agent.turn.counted)
            #expect(late.turn.status == agent.turn.status)
        }
        #expect(agent.turn.status == (listsAtEnd ? .waiting(agents: 1) : .done))
    }
}
