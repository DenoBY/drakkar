import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The session Drakkar launches the agent with, which the hook inputs carry.
private let session = "8c2eafc6-7a9b-4ebf-8ad3-5b6c7d8e9fa0"

/// Background subagents that wait for their own shells, and ones `SendMessage` brought back, as working.
///
/// As Claude Code 2.1.310 reports a subagent that ends its turn while its own shell runs: its `SubagentStop`
/// still lists it, the main agent's next `Stop` lists only the shell, and the shell's end starts the
/// subagent again.
@MainActor
@Suite("Waiting subagents")
struct WaitingSubagentTests {
    /// A claude tab behind a shell tab, with Drakkar in the background: every notice is posted.
    private struct Agent {
        let harness: Harness
        let project: ProjectStore
        let tab: TabModel
        let pane: PaneModel

        /// Sends a hook input as Claude Code writes it, as the hook server read it at `date` when given.
        func post(_ json: String, at date: Date? = nil) throws {
            var event = try ClaudeHookEvent(json: Data(json.utf8), agentID: pane.agentID)
            event.receivedAt = date
            harness.store.handle(event)
        }

        /// The bodies of the notifications posted so far.
        var posted: [String] { harness.notifier.posted.withLock { $0.map(\.body) } }

        /// Has the agent's session registry list the agent's process `pid`, and waits until the pane has it.
        func listProcess(_ pid: Int32) async -> Bool {
            guard await harness.list([AgentPresence(pid: pid, sessionID: session)]) else { return false }
            return await eventually { pane.processID == pid }
        }
    }

    private func agent(wakeGrace: Duration = .milliseconds(50)) async throws -> Agent {
        let harness = Harness(
            turns: .harness(wakeGrace: wakeGrace, probeInterval: .milliseconds(20), checkInterval: .milliseconds(20))
        )
        let project = await harness.open()
        let tab = project.newClaudeTab(session: session)
        let pane = try #require(tab.agentPane)
        try #require(await eventually { pane.command != nil })
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
        project.tabState.newTab(.shell)
        harness.store.appWindows.isActive = false
        return Agent(harness: harness, project: project, tab: tab, pane: pane)
    }

    @Test("A subagent waiting for its own shell is a working agent at the Stop that lists only the shell")
    func subagentAwaitsItsShell() async throws {
        let agent = try await agent()
        let shell = Hook.shell("b1", "Scripts/check.sh")
        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.stop("[\(Hook.subagent("a1"))]"))
        #expect(agent.pane.statusWord == "waiting · 1 agent")
        #expect(await eventually { agent.posted == ["Finished"] })

        try agent.post(Hook.backgroundShell(by: "a1", id: "b1", command: "Scripts/check.sh"))
        try agent.post(Hook.subagentStop("a1", tasks: "[\(Hook.subagent("a1")),\(shell)]"))
        #expect(agent.pane.statusWord == "waiting · 1 agent")
        // Claude Code tells the agent its subagent waits on its own work, and leaves it out of the list.
        try agent.post(Hook.wakeUp("a1"))
        try agent.post(Hook.stop("[\(shell)]"))
        #expect(agent.pane.status == .waiting(agents: 1))
        #expect(agent.pane.statusWord == "waiting · 1 agent")
        try await Task.sleep(for: .milliseconds(150))
        #expect(agent.pane.statusWord == "waiting · 1 agent")
        #expect(agent.posted == ["Finished"])

        // The shell is done: Claude Code starts the subagent again, it reports, the agent ends its turn.
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.subagentStop("a1", tasks: "[\(Hook.subagent("a1"))]"))
        try agent.post(Hook.wakeUp("a1"))
        try agent.post(Hook.stop("[]"))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })
    }

    @Test("A subagent waiting for its own shell that listens like a server holds the agent; the shell is not checked")
    func subagentServerHolds() async throws {
        let agent = try await agent()
        agent.harness.serverProbe.serving.withLock { $0 = ["Scripts/scenarios.sh"] }
        #expect(await agent.listProcess(4242))
        let shell = Hook.shell("b1", "Scripts/scenarios.sh")
        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.backgroundShell(by: "a1", id: "b1", command: "Scripts/scenarios.sh"))
        try agent.post(Hook.subagentStop("a1", tasks: "[\(Hook.subagent("a1")),\(shell)]"))
        try agent.post(Hook.wakeUp("a1"))
        try agent.post(Hook.stop("[\(shell)]"))
        #expect(agent.pane.statusWord == "waiting · 1 agent")
        try await Task.sleep(for: .milliseconds(150))
        #expect(agent.pane.statusWord == "waiting · 1 agent")
        #expect(agent.harness.serverProbe.asked.withLock { $0.isEmpty })
        #expect(agent.pane.subagents.servers.isEmpty)
        #expect(await eventually { agent.posted == ["Finished"] })

        // The shell ends: Claude Code starts the subagent again, it reports, the agent ends its turn.
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.subagentStop("a1", tasks: "[\(Hook.subagent("a1"))]"))
        try agent.post(Hook.wakeUp("a1"))
        try agent.post(Hook.stop("[]"))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })
    }

    @Test("A subagent waiting for a monitor it started is a working agent; the monitor is not checked for a server")
    func subagentAwaitsItsMonitor() async throws {
        let agent = try await agent()
        agent.harness.serverProbe.serving.withLock { $0 = ["tail -f app.log"] }
        #expect(await agent.listProcess(4242))
        let monitor = Hook.shell("m1", "tail -f app.log")
        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.monitor(by: "a1", id: "m1", command: "tail -f app.log"))
        try agent.post(Hook.subagentStop("a1", tasks: "[\(Hook.subagent("a1")),\(monitor)]"))
        try agent.post(Hook.wakeUp("a1"))
        try agent.post(Hook.stop("[\(monitor)]"))
        #expect(agent.pane.statusWord == "waiting · 1 agent")
        try await Task.sleep(for: .milliseconds(150))
        #expect(agent.pane.statusWord == "waiting · 1 agent")
        #expect(agent.harness.serverProbe.asked.withLock { $0.isEmpty })
    }

    @Test(
        "A subagent's monitor with a time limit holds waiting · 1 agent until its deadline, then done with no second Finished"
    )
    func subagentMonitorDeadline() async throws {
        // Nothing wakes the agent for a subagent's task: it is done at once, not past a wake grace.
        let agent = try await agent(wakeGrace: .seconds(60))
        let clock = agent.harness.clock.stop()
        let monitor = Hook.shell("m1", "tail -f app.log")
        try agent.post(Hook.prompt())
        try agent.post(Hook.launched("a1"))
        try agent.post(Hook.subagentStart("a1"))
        let started = Hook.monitor(by: "a1", id: "m1", command: "tail -f app.log", timeoutMs: 1_800_000)
        try agent.post(started, at: clock.date)
        // It reports and ends its turn; nothing wakes it once its monitor is stopped.
        try agent.post(Hook.subagentStop("a1", tasks: "[\(Hook.subagent("a1")),\(monitor)]"))
        try agent.post(Hook.wakeUp("a1"))
        try agent.post(Hook.stop("[\(monitor)]"))
        #expect(agent.pane.statusWord == "waiting · 1 agent")
        try await Task.sleep(for: .milliseconds(100))
        #expect(agent.pane.statusWord == "waiting · 1 agent")
        #expect(await eventually { agent.posted == ["Finished"] })

        clock.date += 1900
        #expect(await eventually { agent.pane.status == .done })
        await agent.harness.noticesTold()
        #expect(agent.posted == ["Finished"])
        #expect(agent.pane.subagents.tasks.isEmpty)
    }

    @Test("Once its Agent call returned, a subagent's shell still running is the agent's: waiting · 1 shell")
    func finishedSubagentLeavesItsShell() async throws {
        let agent = try await agent()
        let shell = Hook.shell("b1", "make")
        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.backgroundShell(by: "a1", id: "b1", command: "make"))
        try agent.post(Hook.subagentStop("a1", tasks: "[\(shell)]"))
        try agent.post(Hook.answered("a1"))
        try agent.post(Hook.stop("[\(shell)]"))
        #expect(agent.pane.statusWord == "waiting · 1 shell")
    }

    @Test("A subagent SendMessage brought back works again until it stops")
    func resumedSubagentWorks() async throws {
        let agent = try await agent()
        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.subagentStop("a1", tasks: "[\(Hook.subagent("a1"))]"))
        try agent.post(Hook.answered("a1"))
        try agent.post(Hook.stop("[]"))
        #expect(agent.pane.status == .done)

        try agent.post(Hook.prompt("Tell it to also handle renames"))
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.stop("[\(Hook.subagent("a1"))]"))
        #expect(agent.pane.statusWord == "waiting · 1 agent")

        try agent.post(Hook.subagentStop("a1", tasks: "[\(Hook.subagent("a1"))]"))
        try agent.post(Hook.wakeUp("a1"))
        try agent.post(Hook.stop("[]"))
        #expect(agent.pane.status == .done)
    }

    @Test(
        "A subagent waiting for its own shell may work in its copy past the Stop without it; done, it is free until resumed"
    )
    func copyWorksWhileSubagentAwaits() throws {
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: "/tmp/shop",
            name: "agent-a1",
            branch: "drakkar/agent-a1",
            base: "abc",
            createdBy: .subagent,
            agentName: "agent-a1",
            sessionID: session,
            paneID: "pane-1"
        )
        let path = URL(filePath: "/tmp/shop-agents/agent-a1", directoryHint: .isDirectory)
        var activity = SubagentActivity(copyNames: AgentDefinitions.known.registry.subagentCopyNames)
        var translator = ClaudeHookTranslator()
        let record = { (json: String) in
            guard let event = translator.translate(try ClaudeHookEvent(json: Data(json.utf8), agentID: "pane-1")) else {
                return
            }
            activity.record(event)
        }
        let mayWork = { activity.mayWork(in: marker, at: path, liveSessions: [session]) }
        let shell = Hook.shell("b1", "Scripts/check.sh")

        try record(Hook.subagentStart("a1"))
        try record(Hook.launched("a1"))
        try record(Hook.backgroundShell(by: "a1", id: "b1", command: "Scripts/check.sh"))
        try record(Hook.subagentStop("a1", tasks: "[\(Hook.subagent("a1")),\(shell)]"))
        try record(Hook.wakeUp("a1"))
        try record(Hook.stop("[\(shell)]"))
        #expect(mayWork())

        try record(Hook.subagentStart("a1"))
        try record(Hook.subagentStop("a1", tasks: "[\(Hook.subagent("a1"))]"))
        try record(Hook.wakeUp("a1"))
        try record(Hook.stop("[]"))
        #expect(!mayWork())

        // SendMessage brings it back.
        try record(Hook.subagentStart("a1"))
        #expect(mayWork())
        try record(Hook.stop("[\(Hook.subagent("a1"))]"))
        #expect(mayWork())
        try record(Hook.subagentStop("a1", tasks: "[\(Hook.subagent("a1"))]"))
        try record(Hook.stop("[]"))
        #expect(!mayWork())
    }
}

/// Hook inputs as Claude Code 2.1.310 writes them.
private enum Hook {
    private static let common =
        #""session_id":"\#(session)","transcript_path":"/tmp/s1.jsonl","cwd":"/tmp/repo","permission_mode":"auto""#

    static func prompt(_ text: String = "Write the ring buffer") -> String {
        #"{"hook_event_name":"UserPromptSubmit",\#(common),"prompt":"\#(text)"}"#
    }

    static func subagentStart(_ id: String) -> String {
        #"{"hook_event_name":"SubagentStart",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose"}"#
    }

    /// The main agent's `PostToolUse` of the `Agent` call that sent subagent `id` to the background.
    static func launched(_ id: String) -> String {
        #"{"hook_event_name":"PostToolUse",\#(common),"tool_name":"Agent","tool_input":{"prompt":"Fix it"},"#
            + #""tool_response":{"status":"async_launched","agentId":"\#(id)","description":"Fix it"}}"#
    }

    /// The `PostToolUse` of subagent `agent` for a `Bash` call that runs `command` in the background as task `id`.
    static func backgroundShell(by agent: String, id: String, command: String) -> String {
        #"{"hook_event_name":"PostToolUse",\#(common),"agent_id":"\#(agent)","agent_type":"general-purpose","#
            + #""tool_name":"Bash","tool_input":{"command":"\#(command)","run_in_background":true},"#
            + #""tool_response":{"stdout":"","stderr":"","interrupted":false,"isImage":false,"#
            + #""noOutputExpected":false,"backgroundTaskId":"\#(id)"},"tool_use_id":"toolu_2"}"#
    }

    /// The `PostToolUse` of subagent `agent` for a `Monitor` call that follows `command` as task `id`, until
    /// `timeoutMs` is up or, without it, until stopped.
    static func monitor(by agent: String, id: String, command: String, timeoutMs: Int? = nil) -> String {
        let limit = timeoutMs.map { #""timeoutMs":\#($0),"persistent":false"# } ?? #""timeoutMs":0,"persistent":true"#
        let asked = timeoutMs.map { #","timeout_ms":\#($0)"# } ?? ""
        return #"{"hook_event_name":"PostToolUse",\#(common),"agent_id":"\#(agent)","agent_type":"general-purpose","#
            + #""tool_name":"Monitor","tool_input":{"command":"\#(command)","description":"log"\#(asked)},"#
            + #""tool_response":{"taskId":"\#(id)",\#(limit)},"tool_use_id":"toolu_3"}"#
    }

    /// The main agent's `PostToolUse` of the `Agent` call that returned the answer of subagent `id`.
    static func answered(_ id: String) -> String {
        #"{"hook_event_name":"PostToolUse",\#(common),"tool_name":"Agent","tool_input":{"prompt":"Fix it"},"#
            + #""tool_response":{"status":"completed","agentId":"\#(id)","content":[]}}"#
    }

    /// The `background_tasks` entry of running subagent `id`.
    static func subagent(_ id: String) -> String {
        #"{"id":"\#(id)","type":"subagent","status":"running","description":"Task \#(id)","agent_type":"general-purpose"}"#
    }

    /// The `background_tasks` entry of running shell `id`, which runs `command`.
    static func shell(_ id: String, _ command: String) -> String {
        #"{"id":"\#(id)","type":"shell","status":"running","description":"Task \#(id)","command":"\#(command)"}"#
    }

    /// The main agent's `Stop` whose `background_tasks` is `tasks`.
    static func stop(_ tasks: String) -> String {
        #"{"hook_event_name":"Stop",\#(common),"stop_hook_active":false,"#
            + #""last_assistant_message":"Waiting.","background_tasks":\#(tasks),"session_crons":[]}"#
    }

    static func subagentStop(_ id: String, tasks: String) -> String {
        #"{"hook_event_name":"SubagentStop",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose","#
            + #""stop_hook_active":false,"agent_transcript_path":"/tmp/a.jsonl","background_tasks":\#(tasks),"#
            + #""session_crons":[]}"#
    }

    /// The prompt Claude Code wakes the agent with when background agent `id` stopped.
    static func wakeUp(_ id: String) -> String {
        let xml =
            #"<task-notification>\n<task-id>\#(id)</task-id>\n<status>completed</status>\n"#
            + #"<summary>Agent \"Task \#(id)\" is waiting on its own background work</summary>\n</task-notification>"#
        return prompt(xml)
    }
}
