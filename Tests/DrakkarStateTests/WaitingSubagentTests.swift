import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// A background subagent that ends its turn while its own shell runs, as Claude Code 2.1.310 reports it:
/// its `SubagentStop` still lists it, the main agent's next `Stop` lists only the shell, and the shell's
/// end starts the subagent again. Such a subagent works, and so does one `SendMessage` brought back.
@MainActor
@Suite("Waiting subagents")
struct WaitingSubagentTests {
    private static let session = "s1"

    /// A claude tab behind a shell tab, with Drakkar in the background: every notice is posted.
    private struct Agent {
        let harness: Harness
        let project: ProjectStore
        let tab: TabModel
        let pane: PaneModel

        /// Sends a hook input as Claude Code writes it.
        func post(_ json: String) throws {
            harness.store.handle(try HookEvent(json: Data(json.utf8), agentID: pane.agentID))
        }

        /// The bodies of the notifications posted so far.
        var posted: [String] { harness.notifier.posted.withLock { $0.map(\.body) } }
    }

    private func agent() async throws -> Agent {
        let harness = Harness()
        harness.store.agentWakeGrace = .milliseconds(50)
        harness.store.serverProbeInterval = .milliseconds(20)
        let project = await harness.open()
        let tab = project.newTab(.claude)
        let pane = try #require(tab.agentPane)
        harness.store.handle(HookEvent(name: .sessionStart, sessionID: Self.session, agentID: pane.agentID))
        project.newTab(.shell)
        harness.store.isActive = false
        return Agent(harness: harness, project: project, tab: tab, pane: pane)
    }

    @Test("A subagent waiting for its own shell is a working agent at the Stop that lists only the shell")
    func subagentAwaitsItsShell() async throws {
        let agent = try await agent()
        // Its tests listen on a port, as a server's would: the subagent still waits for them.
        agent.harness.serverProbe.serving.withLock { $0 = ["Scripts/check.sh"] }
        agent.pane.processID = 4242
        let shell = Hook.shell("b1", "Scripts/check.sh")
        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.stop("[\(Hook.subagent("a1"))]"))
        #expect(agent.pane.statusWord == "waiting · 1 agent")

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
        #expect(agent.posted.isEmpty)
        #expect(agent.harness.serverProbe.asked.withLock { $0.isEmpty })

        // The shell is done: Claude Code starts the subagent again, it reports, the agent ends its turn.
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.subagentStop("a1", tasks: "[\(Hook.subagent("a1"))]"))
        try agent.post(Hook.wakeUp("a1"))
        try agent.post(Hook.stop("[]"))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("A subagent SendMessage brought back works again until it stops")
    func resumedSubagentWorks() async throws {
        let agent = try await agent()
        try agent.post(Hook.prompt())
        try agent.post(Hook.subagentStart("a1"))
        try agent.post(Hook.subagentStop("a1", tasks: "[\(Hook.subagent("a1"))]"))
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
            sessionID: Self.session,
            paneID: "pane-1"
        )
        let path = URL(filePath: "/tmp/shop-agents/agent-a1", directoryHint: .isDirectory)
        var activity = SubagentActivity()
        let record = { (json: String) in activity.record(try HookEvent(json: Data(json.utf8), agentID: "pane-1")) }
        let mayWork = { activity.mayWork(in: marker, at: path, liveSessions: [Self.session]) }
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
        #""session_id":"s1","transcript_path":"/tmp/s1.jsonl","cwd":"/tmp/repo","permission_mode":"auto""#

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

    /// Subagent `agent`'s `PostToolUse` of a `Bash` call that runs `command` in the background as task `id`.
    static func backgroundShell(by agent: String, id: String, command: String) -> String {
        #"{"hook_event_name":"PostToolUse",\#(common),"agent_id":"\#(agent)","agent_type":"general-purpose","#
            + #""tool_name":"Bash","tool_input":{"command":"\#(command)","run_in_background":true},"#
            + #""tool_response":{"stdout":"","stderr":"","interrupted":false,"isImage":false,"#
            + #""noOutputExpected":false,"backgroundTaskId":"\#(id)"},"tool_use_id":"toolu_2"}"#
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
