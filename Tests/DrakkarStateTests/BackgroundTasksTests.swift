import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// An agent's turn while its background shells, monitors or workflows run: `waiting · 1 shell`, and one
/// "Finished" once Claude Code wakes it with their results and it ends its turn.
@MainActor
@Suite("Background tasks")
struct BackgroundTasksTests {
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
        let project = await harness.open()
        let tab = project.newTab(.claude)
        let pane = try #require(tab.agentPane)
        harness.store.handle(HookEvent(name: .sessionStart, sessionID: "s1", agentID: pane.agentID))
        project.newTab(.shell)
        harness.store.isActive = false
        return Agent(harness: harness, project: project, tab: tab, pane: pane)
    }

    @Test("background_tasks gives the running shells, monitors, workflows and other tasks by id")
    func decoded() throws {
        let tasks = """
            [{"id":"b1","type":"shell","status":"running","description":"checks","command":"Scripts/check.sh"},
            {"id":"b2","type":"shell","status":"completed","description":"build","command":"swift build"},
            {"id":"m1","type":"monitor","status":"running","description":"logs","server":"logs","tool":"tail"},
            {"id":"w1","type":"workflow","status":"pending","description":"review","name":"review"},
            {"id":"t1","type":"MCP task","status":"running","description":"export"},
            {"id":"d1","type":"dream","status":"running","description":"dreaming"},
            {"id":"a1","type":"subagent","status":"running","description":"Docs","agent_type":"general-purpose"},
            {"id":"s9","type":"subagent","status":"running","description":"main","agent_type":"main-session"}]
            """
        let stop = try HookEvent(json: Data(Payload.stop(tasks).utf8))
        #expect(stop.backgroundAgents == ["a1"])
        #expect(stop.backgroundTasks == ["b1": .shell, "m1": .monitor, "w1": .workflow, "t1": .other])
        #expect(try HookEvent(json: Data(Payload.stop("[]").utf8)).backgroundTasks == [:])
        #expect(try HookEvent(json: Data(Payload.stop(nil).utf8)).backgroundTasks == nil)
    }

    @Test("A Stop with a running shell waits for it, busy and with no notice; its wake-up ends with one Finished")
    func shellWaits() async throws {
        let agent = try await agent()
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop(Payload.shells(["b1"])))
        #expect(agent.pane.status == .waiting(agents: 0, tasks: BackgroundTaskCounts(shells: 1)))
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        #expect(agent.project.counts.waiting == 1)
        #expect(agent.project.counts.working == 0)
        #expect(agent.pane.displayStatus.isBusy)
        #expect(agent.tab.closingInterrupts)
        #expect(agent.harness.store.isAnyAgentWorking)
        // No hook tells of the shell's end: past the wake grace the agent still waits.
        try await Task.sleep(for: .milliseconds(150))
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        #expect(agent.posted.isEmpty)
        #expect(agent.project.unseenEvent(of: agent.tab) == nil)

        // Claude Code wakes the agent with the shell's result; its turn ends with nothing in flight.
        try agent.post(Payload.wakeUp("b1"))
        #expect(agent.pane.status == .working)
        try agent.post(Payload.stop("[]"))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished"] })
        #expect(!agent.harness.store.isAnyAgentWorking)
    }

    @Test("Subagents and tasks together: waiting · 1 agent · 1 shell; the subagent's end leaves waiting · 1 shell")
    func withSubagents() async throws {
        let agent = try await agent()
        let shell = #"{"id":"b1","type":"shell","status":"running","description":"checks","command":"make"}"#
        let subagent =
            #"{"id":"a1","type":"subagent","status":"running","description":"Docs","agent_type":"general-purpose"}"#
        try agent.post(Payload.prompt())
        try agent.post(Payload.subagentStart("a1"))
        try agent.post(Payload.stop("[\(subagent),\(shell)]"))
        #expect(agent.pane.statusWord == "waiting · 1 agent · 1 shell")

        try agent.post(Payload.subagentStop("a1", tasks: "[\(subagent),\(shell)]"))
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        // The shell still runs: the subagent's end does not end the turn.
        try await Task.sleep(for: .milliseconds(150))
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        #expect(agent.posted.isEmpty)

        try agent.post(Payload.wakeUp("a1"))
        try agent.post(Payload.stop("[\(shell)]"))
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        try agent.post(Payload.wakeUp("b1"))
        try agent.post(Payload.stop("[]"))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("A Monitor call's task, listed as a shell, counts as a monitor; words go agents, shells, monitors")
    func monitorTool() async throws {
        let agent = try await agent()
        try agent.post(Payload.prompt())
        try agent.post(
            #"{"hook_event_name":"PostToolUse",\#(Payload.common),"tool_name":"Monitor","#
                + #""tool_input":{"command":"tail -f app.log","description":"app log"},"#
                + #""tool_response":{"taskId":"m1","timeoutMs":0,"persistent":true}}"#
        )
        try agent.post(Payload.stop(Payload.shells(["b1", "b2", "m1"])))
        #expect(agent.pane.statusWord == "waiting · 2 shells · 1 monitor")
        // The user's prompt forgets what runs, not which task is a monitor.
        try agent.post(Payload.prompt("and the docs"))
        #expect(agent.pane.status == .working)
        try agent.post(Payload.stop(Payload.shells(["m1"])))
        #expect(agent.pane.statusWord == "waiting · 1 monitor")
    }

    @Test("Claude Code's own housekeeping in the list is not waited for: the agent is done")
    func housekeepingNotCounted() async throws {
        let agent = try await agent()
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop(#"[{"id":"d1","type":"dream","status":"running","description":"dreaming"}]"#))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("The user's prompt while a shell runs forgets it; the next Stop's list brings it back")
    func userPromptForgets() async throws {
        let agent = try await agent()
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop(Payload.shells(["b1"])))
        try agent.post(Payload.prompt("and also this"))
        #expect(agent.pane.subagents.tasks.isEmpty)
        try agent.post(Payload.stop(Payload.shells(["b1"])))
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        #expect(agent.posted.isEmpty)
    }

    @Test("The words count each kind; workspaces come last")
    func words() {
        let tasks = BackgroundTaskCounts(shells: 2, monitors: 1, workflows: 1, others: 3)
        #expect(
            AgentStatus.waiting(agents: 1, tasks: tasks, workspaces: 2).word
                == "waiting · 1 agent · 2 shells · 1 monitor · 1 workflow · 3 tasks · 2 workspaces"
        )
        let shell = AgentStatus.waiting(agents: 0, tasks: BackgroundTaskCounts(shells: 1))
        #expect(shell.holding(workspaces: 1).word == "waiting · 1 shell · 1 workspace")
        #expect(!shell.holding(workspaces: 1).waitsOnlyForWorkspaces)
        #expect(shell.closingInterrupts)
    }
}

/// Hook inputs as Claude Code 2.1.309 writes them.
private enum Payload {
    static let common =
        #""session_id":"s1","transcript_path":"/tmp/s1.jsonl","cwd":"/tmp/repo","permission_mode":"default""#

    static func prompt(_ text: String = "Run the checks in the background") -> String {
        #"{"hook_event_name":"UserPromptSubmit",\#(common),"prompt":"\#(text)"}"#
    }

    static func subagentStart(_ id: String) -> String {
        #"{"hook_event_name":"SubagentStart",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose"}"#
    }

    /// The `background_tasks` entries of the shells `ids`, all running.
    static func shells(_ ids: [String]) -> String {
        let entries = ids.map {
            #"{"id":"\#($0)","type":"shell","status":"running","description":"Task \#($0)","command":"make"}"#
        }
        return "[" + entries.joined(separator: ",") + "]"
    }

    /// A `Stop` whose `background_tasks` is `tasks`, or has none.
    static func stop(_ tasks: String?) -> String {
        let list = tasks.map { #","background_tasks":\#($0),"session_crons":[]"# } ?? ""
        return #"{"hook_event_name":"Stop",\#(common),"stop_hook_active":false,"#
            + #""last_assistant_message":"Checks are running."\#(list)}"#
    }

    static func subagentStop(_ id: String, tasks: String) -> String {
        #"{"hook_event_name":"SubagentStop",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose","#
            + #""stop_hook_active":false,"agent_transcript_path":"/tmp/a.jsonl","background_tasks":\#(tasks),"#
            + #""session_crons":[]}"#
    }

    /// The prompt Claude Code wakes the agent with when background task `id` finished.
    static func wakeUp(_ id: String) -> String {
        let xml =
            #"<task-notification>\n<task-id>\#(id)</task-id>\n<tool-use-id>toolu_1</tool-use-id>\n"#
            + #"<status>completed</status>\n<summary>Background command \"make\" completed</summary>\n"#
            + #"</task-notification>"#
        return prompt(xml)
    }
}
