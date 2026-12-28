import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The session Drakkar launches the agent with, which the hook inputs carry.
private let session = "7b1d9eb5-6f8a-4dae-9fc2-4a5b6c7d8e9f"

@MainActor
@Suite("Background agents")
struct BackgroundAgentsTests {
    /// A claude tab behind a shell tab, with Drakkar in the background: every notice is posted.
    private struct Agent {
        let harness: Harness
        let project: ProjectStore
        let tab: TabModel
        let pane: PaneModel

        func send(_ name: ClaudeHookEvent.Name, subagent: String? = nil, tool: String? = nil, source: String? = nil) {
            harness.store.handle(
                ClaudeHookEvent(
                    name: name,
                    sessionID: session,
                    agentID: pane.agentID,
                    subagentID: subagent,
                    toolName: tool,
                    source: source
                )
            )
        }

        /// Sends a hook input as Claude Code writes it.
        func post(_ json: String) throws {
            harness.store.handle(try ClaudeHookEvent(json: Data(json.utf8), agentID: pane.agentID))
        }

        /// The bodies of the notifications posted so far.
        var posted: [String] { harness.notifier.posted.withLock { $0.map(\.body) } }
    }

    private func agent(turns: AgentTurnTimings = .harness(wakeGrace: .milliseconds(50))) async throws -> Agent {
        let harness = Harness(turns: turns)
        let project = await harness.open()
        let tab = project.newClaudeTab(session: session)
        let pane = try #require(tab.agentPane)
        try #require(await eventually { pane.command != nil })
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
        project.tabState.newTab(.shell)
        harness.store.appWindows.isActive = false
        return Agent(harness: harness, project: project, tab: tab, pane: pane)
    }

    /// The agent sends two subagents to the background and ends its turn.
    private func stopWithTwoRunning(_ agent: Agent) {
        agent.send(.userPromptSubmit, source: "user")
        agent.send(.subagentStart, subagent: "a1")
        agent.send(.subagentStart, subagent: "a2")
        agent.send(.stop)
    }

    @Test(
        "The answer while two background subagents run is Finished with a ring; their reports tell nothing till the last"
    )
    func answerThenLastTurn() async throws {
        let agent = try await agent()
        stopWithTwoRunning(agent)
        #expect(agent.pane.status == .waiting(agents: 2))
        #expect(agent.pane.statusWord == "waiting · 2 agents")
        #expect(agent.project.unseenEvent(of: agent.tab) == .done)
        #expect(await eventually { agent.posted == ["Finished"] })

        agent.send(.subagentStop, subagent: "a1")
        #expect(agent.pane.statusWord == "waiting · 1 agent")
        #expect(agent.project.unseenEvent(of: agent.tab) == .done)
        // Claude Code wakes the agent with the subagent's result; its next Stop still waits for a2.
        agent.send(.userPromptSubmit, source: "system")
        #expect(agent.pane.status == .working)
        #expect(agent.project.unseenEvent(of: agent.tab) == .done)
        agent.send(.stop)
        #expect(agent.pane.status == .waiting(agents: 1))
        #expect(agent.project.unseenEvent(of: agent.tab) == .done)
        await agent.harness.noticesTold()
        #expect(agent.posted == ["Finished"])

        agent.send(.subagentStop, subagent: "a2")
        agent.send(.userPromptSubmit, source: "system")
        agent.send(.stop)
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })
        #expect(agent.project.unseenEvent(of: agent.tab) == .done)
    }

    @Test(
        "An answer not seen stays in the window through a wake and the last turn, one notice; the next prompt takes it"
    )
    func unseenAnswerStays() async throws {
        let agent = try await agent()
        let store = agent.harness.store
        store.appWindows.isActive = true
        store.appWindows.keyWindowID = store.appWindows.window(of: agent.project)?.id
        func shown() async -> [DrakkarStateTests.AgentNotice.Kind] {
            await agent.harness.noticesTold()
            return store.notices.map(\.kind)
        }
        stopWithTwoRunning(agent)
        #expect(await shown() == [.finished])
        agent.send(.subagentStop, subagent: "a1")
        agent.send(.userPromptSubmit, source: "system")
        #expect(await shown() == [.finished])
        #expect(agent.project.unseenEvent(of: agent.tab) == .done)
        agent.send(.stop)
        agent.send(.subagentStop, subagent: "a2")
        agent.send(.userPromptSubmit, source: "system")
        agent.send(.stop)
        #expect(agent.pane.status == .done)
        #expect(await shown() == [.finished])

        agent.send(.userPromptSubmit, source: "user")
        #expect(await shown().isEmpty)
        #expect(agent.project.unseenEvent(of: agent.tab) == nil)
    }

    @Test("A question takes the ring of an answer not seen; answered, neither is left")
    func questionOverAnswer() async throws {
        let agent = try await agent()
        stopWithTwoRunning(agent)
        #expect(agent.project.unseenEvent(of: agent.tab) == .done)
        agent.send(.permissionRequest, subagent: "a1", tool: "Bash")
        #expect(agent.project.unseenEvent(of: agent.tab) == .needsYou)
        agent.send(.postToolUse, subagent: "a1", tool: "Bash")
        #expect(agent.pane.status == .waiting(agents: 2))
        #expect(agent.project.unseenEvent(of: agent.tab) == nil)
    }

    @Test("An answer in the tab in front tells and rings nothing though subagents run; nor does their end after it")
    func answerInSight() async throws {
        let agent = try await agent()
        agent.harness.store.appWindows.isActive = true
        agent.harness.store.appWindows.keyWindowID = agent.harness.store.appWindows.window(of: agent.project)?.id
        agent.project.tabState.activate(agent.tab)
        stopWithTwoRunning(agent)
        await agent.harness.noticesTold()
        #expect(agent.pane.status == .waiting(agents: 2))
        #expect(agent.harness.store.notices.isEmpty)
        #expect(agent.project.unseenEvent(of: agent.tab) == nil)

        agent.harness.store.appWindows.isActive = false
        agent.send(.subagentStop, subagent: "a1")
        agent.send(.subagentStop, subagent: "a2")
        #expect(await eventually { agent.pane.status == .done })
        await agent.harness.noticesTold()
        #expect(agent.posted.isEmpty)
        #expect(agent.project.unseenEvent(of: agent.tab) == nil)
    }

    @Test("When the agent does not take up its last subagent's result, the tab is done with no second Finished")
    func finishedWithoutWake() async throws {
        let agent = try await agent()
        stopWithTwoRunning(agent)
        #expect(await eventually { agent.posted == ["Finished"] })
        agent.send(.subagentStop, subagent: "a1")
        agent.send(.subagentStop, subagent: "a2")
        #expect(agent.pane.status == .waiting(agents: 0))
        #expect(await eventually { agent.pane.status == .done })
        await agent.harness.noticesTold()
        #expect(agent.posted == ["Finished"])
        #expect(agent.project.unseenEvent(of: agent.tab) == .done)
    }

    @Test("A wait the agent's wake ended does not end a later one early")
    func earlierWaitEndsNothing() async throws {
        let wakes = HeldWaits()
        var turns = AgentTurnTimings.harness()
        turns.afterWakeGrace = wakes.start
        let agent = try await agent(turns: turns)
        let clock = agent.harness.clock.stop()
        agent.send(.userPromptSubmit, source: "user")
        agent.send(.subagentStart, subagent: "a1")
        agent.send(.stop)
        #expect(await eventually { agent.posted == ["Finished"] })
        agent.send(.subagentStop, subagent: "a1")
        #expect(await eventually { wakes.count == 1 })
        // Woken a moment later, it starts another background agent that is quick to finish.
        clock.date += 1
        agent.send(.userPromptSubmit, source: "system")
        agent.send(.subagentStart, subagent: "a2")
        agent.send(.stop)
        agent.send(.subagentStop, subagent: "a2")
        #expect(await eventually { wakes.count == 2 })
        // Past the first wait, before the second ends.
        wakes.lapse(0)
        await agent.harness.hooks.engine.withLock { $0 }?.waitForQueued()
        #expect(await agent.harness.hostTurn(of: agent.pane)?.status == .waiting(agents: 0))
        #expect(agent.pane.status == .waiting(agents: 0))
        #expect(agent.posted == ["Finished"])
        wakes.lapse(1)
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })
    }

    @Test("A subagent's question over the agent's own tells its own; answered, the agent's comes back")
    func subagentQuestionOverAgents() async throws {
        let agent = try await agent()
        agent.send(.subagentStart, subagent: "a1")
        try agent.post(
            #"{"session_id":"\#(session)","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make"}}"#
        )
        #expect(agent.pane.activity == "Asks to run · make")
        try agent.post(
            #"""
            {"session_id":"\#(session)","agent_id":"a1","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion",
             "tool_input":{"questions":[{"question":"Which port?"}]}}
            """#
        )
        #expect(agent.pane.activity == "Asks you · Which port?")
        agent.send(.postToolUse, subagent: "a1", tool: "AskUserQuestion")
        #expect(agent.pane.status == .needsYou)
        #expect(agent.pane.activity == "Asks to run · make")
        agent.send(.postToolUse, tool: "Bash")
        #expect(agent.pane.status == .working)
        #expect(agent.pane.ask == nil)
    }

    @Test("The agent that asks while its subagent's question is up still needs the user once that is answered")
    func agentQuestionUnderSubagents() async throws {
        let agent = try await agent()
        agent.send(.subagentStart, subagent: "a1")
        try agent.post(
            #"""
            {"session_id":"\#(session)","agent_id":"a1","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion",
             "tool_input":{"questions":[{"question":"Which port?"}]}}
            """#
        )
        try agent.post(
            #"{"session_id":"\#(session)","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make"}}"#
        )
        #expect(agent.pane.activity == "Asks to run · make")
        agent.send(.postToolUse, subagent: "a1", tool: "AskUserQuestion")
        #expect(agent.pane.status == .needsYou)
        #expect(agent.pane.activity == "Asks to run · make")
    }

    @Test("A subagent's own events leave the tab's status alone; its question needs the user at once")
    func subagentQuestion() async throws {
        let agent = try await agent()
        stopWithTwoRunning(agent)
        #expect(await eventually { agent.posted == ["Finished"] })
        agent.send(.preToolUse, subagent: "a1", tool: "Bash")
        agent.send(.postToolUse, subagent: "a1", tool: "Bash")
        #expect(agent.pane.status == .waiting(agents: 2))

        agent.send(.permissionRequest, subagent: "a2", tool: "Bash")
        #expect(agent.pane.status == .needsYou)
        #expect(await eventually { agent.posted == ["Finished", "Asks to use · Bash"] })
        // a1 stops while a2 asks: the question stays up.
        agent.send(.subagentStop, subagent: "a1")
        #expect(agent.pane.status == .needsYou)
        // Answered: a2 goes on, the tab waits for it again.
        agent.send(.postToolUse, subagent: "a2", tool: "Bash")
        #expect(agent.pane.status == .waiting(agents: 1))
        try await Task.sleep(for: .milliseconds(100))
        #expect(agent.posted == ["Finished", "Asks to use · Bash"])
    }

    @Test("While the agent works, a subagent's events change nothing; a foreground one leaves nothing to wait for")
    func foregroundSubagent() async throws {
        let agent = try await agent()
        agent.send(.userPromptSubmit, source: "user")
        agent.send(.subagentStart, subagent: "f1")
        agent.send(.preToolUse, subagent: "f1", tool: "Read")
        agent.send(.postToolUse, subagent: "f1", tool: "Read")
        #expect(agent.pane.status == .working)
        // Its call returned the answer; the SubagentStop got lost.
        agent.harness.store.handle(
            ClaudeHookEvent(
                name: .postToolUse,
                sessionID: session,
                agentID: agent.pane.agentID,
                toolName: "Agent",
                toolAgentID: "f1",
                toolStatus: "completed"
            )
        )
        agent.send(.stop)
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("The user's next prompt, or the end of the session, forgets subagents whose SubagentStop got lost")
    func resets() async throws {
        let agent = try await agent()
        stopWithTwoRunning(agent)
        #expect(await eventually { agent.posted.count == 1 })
        agent.send(.userPromptSubmit, source: "user")
        #expect(agent.pane.status == .working)
        agent.send(.stop)
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted.count == 2 })

        stopWithTwoRunning(agent)
        #expect(agent.pane.status == .waiting(agents: 2))
        #expect(await eventually { agent.posted.count == 3 })
        agent.send(.sessionEnd)
        #expect(agent.pane.status == .idle)
        agent.send(.userPromptSubmit)
        agent.send(.stop)
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == Array(repeating: "Finished", count: 4) })
    }

    @Test("Rollups rank needs you over working over waiting over done; the dot word counts the agents")
    func rollup() {
        let waiting = AgentStatus.waiting(agents: 1)
        #expect(AgentStatus.rollup([.done, waiting]) == waiting)
        #expect(AgentStatus.rollup([waiting, .working, .done]) == .working)
        #expect(AgentStatus.rollup([waiting, .needsYou, .working]) == .needsYou)
        #expect(AgentStatus.rollup([waiting, .error]) == .error)
        #expect(waiting.isBusy)
        #expect(AgentStatus.waiting(agents: 3).word == "waiting · 3 agents")
    }

    @Test("A prompt Claude Code injects is told from the user's")
    func injectedPrompt() throws {
        func prompt(_ source: String?) throws -> ClaudeHookEvent {
            var fields = #"{"hook_event_name":"UserPromptSubmit","session_id":"\#(session)","prompt":"x""#
            if let source { fields += #","source":"\#(source)""# }
            return try ClaudeHookEvent(json: Data((fields + "}").utf8))
        }
        #expect(try prompt("system").isInjectedPrompt)
        #expect(try !prompt("user").isInjectedPrompt)
        #expect(try !prompt("sdk").isInjectedPrompt)
        #expect(try !prompt(nil).isInjectedPrompt)
        // Claude Code 2.1.303 sends no source: its wake-up is the task-notification XML.
        #expect(try ClaudeHookEvent(json: Data(Real.wakeUp("a1").utf8)).isInjectedPrompt)
        #expect(
            try !ClaudeHookEvent(json: Data(Real.prompt("Check <task-notification> handling").utf8)).isInjectedPrompt
        )
    }

    // MARK: - Hook inputs as Claude Code 2.1.303 sends them

    @Test("background_tasks keeps the running and pending subagents; shells, ended tasks and a main session are not")
    func backgroundTasksDecoded() throws {
        let tasks = """
            [{"id":"a1","type":"subagent","status":"running","description":"Write tests","agent_type":"general-purpose"},
            {"id":"a2","type":"local_agent","status":"pending","description":"Docs"},
            {"id":"a3","type":"subagent","status":"completed","description":"Done","agent_type":"Explore"},
            {"id":"b1","type":"shell","status":"running","description":"dev server","command":"npm run dev"},
            {"id":"s9","type":"subagent","status":"running","description":"main","agent_type":"main-session"},
            "odd"]
            """
        let stop = try ClaudeHookEvent(json: Data(Real.stop(tasks: tasks).utf8))
        #expect(stop.backgroundAgents == ["a1", "a2"])
        let none = try ClaudeHookEvent(json: Data(Real.stop(tasks: "[]").utf8))
        #expect(none.backgroundAgents == [])
        let older = try ClaudeHookEvent(json: Data(Real.stop(tasks: nil).utf8))
        #expect(older.backgroundAgents == nil)
    }

    @Test("A running observer in background_tasks is not waited for: the agent is done")
    func observerNotCounted() async throws {
        let observer =
            #"{"id":"a9","type":"subagent","status":"running","description":"reviewer@main","agent_type":"reviewer"}"#
        let subagent =
            #"{"id":"a1","type":"subagent","status":"running","description":"Write tests","agent_type":"general-purpose"}"#
        let both = try ClaudeHookEvent(json: Data(Real.stop(tasks: "[\(observer),\(subagent)]").utf8))
        #expect(both.backgroundAgents == ["a1"])

        let agent = try await agent()
        try agent.post(Real.prompt())
        try agent.post(Real.stop(tasks: "[\(observer)]"))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test(
        "Real payloads: no source on prompts, background_tasks on stops; the wake-ups keep the count and tell nothing till the last"
    )
    func realPayloads() async throws {
        let agent = try await agent()
        try agent.post(Real.prompt())
        try agent.post(Real.subagentStart("a1"))
        try agent.post(Real.subagentStart("a2"))
        try agent.post(Real.stop(running: ["a1", "a2"]))
        #expect(agent.pane.status == .waiting(agents: 2))
        #expect(await eventually { agent.posted == ["Finished"] })

        // At its SubagentStop the stopping agent is still in the list.
        try agent.post(Real.subagentStop("a1", running: ["a1", "a2"]))
        #expect(agent.pane.status == .waiting(agents: 1))
        // Claude Code wakes the agent with a1's result: a prompt without source.
        try agent.post(Real.wakeUp("a1"))
        #expect(agent.pane.status == .working)
        try agent.post(Real.stop(running: ["a2"]))
        #expect(agent.pane.status == .waiting(agents: 1))

        try agent.post(Real.subagentStop("a2", running: ["a2"]))
        try agent.post(Real.wakeUp("a2"))
        try agent.post(Real.stop(running: []))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })
        try await Task.sleep(for: .milliseconds(150))
        #expect(agent.posted == ["Finished", "Finished"])
    }

    @Test("The user's prompt while the agent waits and nothing ended forgets the count; the next Stop's list tells")
    func userPromptWhileWaiting() async throws {
        let agent = try await agent()
        try agent.post(Real.prompt())
        try agent.post(Real.subagentStart("a1"))
        try agent.post(Real.stop(running: ["a1"]))
        #expect(await eventually { agent.posted == ["Finished"] })
        try agent.post(Real.prompt("and also this"))
        #expect(agent.pane.subagents.running.isEmpty)
        // a1 still runs: the list of the next Stop brings it back.
        try agent.post(Real.stop(running: ["a1"]))
        #expect(agent.pane.status == .waiting(agents: 1))
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })
    }

    @Test("The user's prompt right after a subagent's end is the user's, not the wake-up: it forgets the count")
    func userPromptAfterSubagentEnd() async throws {
        let agent = try await agent()
        try agent.post(Real.prompt())
        try agent.post(Real.subagentStart("a1"))
        try agent.post(Real.subagentStart("a2"))
        try agent.post(Real.stop(running: ["a1", "a2"]))
        try agent.post(Real.subagentStop("a1", running: ["a1", "a2"]))
        try agent.post(Real.prompt("now the docs"))
        #expect(agent.pane.status == .working)
        #expect(agent.pane.subagents.running.isEmpty)
        try agent.post(Real.stop(running: ["a2"]))
        #expect(agent.pane.status == .waiting(agents: 1))
    }

    @Test("A background agent stopped from /tasks sends no SubagentStop: the next list drops it")
    func killedAgent() async throws {
        let agent = try await agent()
        try agent.post(Real.prompt())
        try agent.post(Real.subagentStart("a1"))
        try agent.post(Real.subagentStart("a2"))
        try agent.post(Real.stop(running: ["a1", "a2"]))
        // a2 is stopped from /tasks; a1 ends and its list no longer has a2.
        try agent.post(Real.subagentStop("a1", running: ["a1"]))
        #expect(agent.pane.status == .waiting(agents: 0))
        #expect(await eventually { agent.pane.status == .done })
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("A foreground subagent's API error is its stop, with no SubagentStop and no list")
    func failedSubagent() async throws {
        let agent = try await agent()
        try agent.post(Real.prompt())
        try agent.post(Real.subagentStart("f1"))
        try agent.post(Real.subagentFailure("f1"))
        #expect(agent.pane.status == .working)
        #expect(agent.pane.subagents.running.isEmpty)
        // An older Claude Code without the list: the set alone decides.
        try agent.post(Real.stop(tasks: nil))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("A subagent at the usage limit stops; the agent's own limit under a subagent's question shows after it")
    func usageLimit() async throws {
        let agent = try await agent()
        let pane = agent.pane
        try agent.post(Real.prompt())
        try agent.post(Real.subagentStart("f1"))
        try agent.post(Real.subagentFailure("f1", error: "rate_limit"))
        #expect(pane.status == .working)
        #expect(pane.subagents.running.isEmpty)

        try agent.post(Real.subagentStart("a1"))
        try agent.post(Real.permission(by: "a1"))
        try agent.post(Real.limit(running: ["a1"]))
        #expect(pane.status == .needsYou)
        #expect(pane.subagents.statusUnderAsk == .limit(resetsAt: nil))
        try agent.post(Real.toolDone(by: "a1"))
        #expect(pane.status == .limit(resetsAt: nil))
    }

    @Test("A foreground subagent's permission prompt answered or refused with Esc is over by the registry")
    func foregroundQuestionByRegistry() async throws {
        let agent = try await agent()
        let pane = agent.pane
        try agent.post(Real.prompt())
        try agent.post(Real.subagentStart("f1"))
        try agent.post(Real.permission(by: "f1"))
        #expect(pane.status == .needsYou)
        // Allowed: the registry says busy before any hook of the subagent.
        #expect(
            await agent.harness.list([
                AgentPresence(pid: 7, sessionID: session, status: .busy, statusUpdatedAt: Date().addingTimeInterval(1))
            ])
        )
        #expect(await eventually { pane.status == .working })
        #expect(pane.subagents.asking == nil)
        try agent.post(Real.stop(running: []))
        #expect(pane.status == .done)

        // Asked again and refused with Esc: the turn ends without a hook, the registry says idle.
        try agent.post(Real.prompt())
        try agent.post(Real.subagentStart("f2"))
        try agent.post(Real.permission(by: "f2"))
        #expect(
            await agent.harness.list([
                AgentPresence(pid: 7, sessionID: session, status: .idle, statusUpdatedAt: Date().addingTimeInterval(2))
            ])
        )
        #expect(await eventually { pane.status == .idle })
        #expect(pane.subagents.asking == nil)
    }

    @Test("A background subagent's question while the agent waits stays up over the registry's idle")
    func backgroundQuestionKeepsRegistryOff() async throws {
        let agent = try await agent()
        try agent.post(Real.prompt())
        try agent.post(Real.subagentStart("a1"))
        try agent.post(Real.stop(running: ["a1"]))
        try agent.post(Real.permission(by: "a1"))
        #expect(
            await agent.harness.list([
                AgentPresence(pid: 7, sessionID: session, status: .idle, statusUpdatedAt: Date().addingTimeInterval(1))
            ])
        )
        #expect(await agent.harness.hostTurn(of: agent.pane)?.status == .needsYou)
        #expect(agent.pane.status == .needsYou)
        try agent.post(Real.toolDone(by: "a1"))
        #expect(agent.pane.status == .waiting(agents: 1))
    }
}

/// Hook inputs as Claude Code 2.1.303 writes them: `UserPromptSubmit` without `source`, `Stop` and
/// `SubagentStop` with `background_tasks`.
private enum Real {
    private static let common =
        #""session_id":"\#(session)","transcript_path":"/tmp/s1.jsonl","cwd":"/tmp/repo","permission_mode":"default""#

    static func prompt(_ text: String = "Write the ring buffer") -> String {
        #"{"hook_event_name":"UserPromptSubmit",\#(common),"prompt":"\#(text)"}"#
    }

    static func subagentStart(_ id: String) -> String {
        #"{"hook_event_name":"SubagentStart",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose"}"#
    }

    /// The `background_tasks` entries of the subagents `ids`, all running.
    private static func tasks(_ ids: [String]) -> String {
        let entries = ids.map {
            #"{"id":"\#($0)","type":"subagent","status":"running","description":"Task \#($0)","agent_type":"general-purpose"}"#
        }
        return "[" + entries.joined(separator: ",") + "]"
    }

    static func stop(running: [String]) -> String {
        stop(tasks: tasks(running))
    }

    /// A `Stop` whose `background_tasks` is `tasks`, or has none.
    static func stop(tasks: String?) -> String {
        let list = tasks.map { #","background_tasks":\#($0),"session_crons":[]"# } ?? ""
        return #"{"hook_event_name":"Stop",\#(common),"stop_hook_active":false,"#
            + #""last_assistant_message":"Done."\#(list)}"#
    }

    static func subagentStop(_ id: String, running: [String]) -> String {
        #"{"hook_event_name":"SubagentStop",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose","#
            + #""stop_hook_active":false,"agent_transcript_path":"/tmp/a.jsonl","background_tasks":\#(tasks(running)),"#
            + #""session_crons":[]}"#
    }

    static func subagentFailure(_ id: String, error: String = "server_error") -> String {
        #"{"hook_event_name":"StopFailure",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose","error":"\#(error)"}"#
    }

    /// The agent's turn ended at the usage limit while subagents `running` run.
    static func limit(running: [String]) -> String {
        #"{"hook_event_name":"StopFailure",\#(common),"error":"rate_limit","background_tasks":\#(tasks(running))}"#
    }

    /// The prompt Claude Code wakes the agent with when background agent `id` finished.
    static func wakeUp(_ id: String) -> String {
        let xml =
            #"<task-notification>\n<task-id>\#(id)</task-id>\n<tool-use-id>toolu_1</tool-use-id>\n"#
            + #"<status>completed</status>\n<summary>Agent \"Task \#(id)\" finished</summary>\n</task-notification>"#
        return prompt(xml)
    }

    static func permission(by id: String) -> String {
        #"{"hook_event_name":"PermissionRequest",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose","#
            + #""tool_name":"Bash","tool_input":{"command":"swift test"}}"#
    }

    static func toolDone(by id: String) -> String {
        #"{"hook_event_name":"PostToolUse",\#(common),"agent_id":"\#(id)","agent_type":"general-purpose","#
            + #""tool_name":"Bash","tool_input":{"command":"swift test"},"tool_response":{"stdout":"ok"}}"#
    }
}
