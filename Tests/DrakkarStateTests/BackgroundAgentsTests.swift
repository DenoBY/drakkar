import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// An agent's turn while its background subagents run: `waiting · N agents`, and one "Finished" at the end.
@MainActor
@Suite("Background agents")
struct BackgroundAgentsTests {
    /// A claude tab behind a shell tab, with Drakkar in the background: every notice is posted.
    private struct Agent {
        let harness: Harness
        let project: ProjectStore
        let tab: TabModel
        let pane: PaneModel

        func send(_ name: HookEvent.Name, subagent: String? = nil, tool: String? = nil, source: String? = nil) {
            harness.store.handle(
                HookEvent(
                    name: name,
                    sessionID: "s1",
                    agentID: pane.agentID,
                    subagentID: subagent,
                    toolName: tool,
                    source: source
                )
            )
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

    /// The agent sends two subagents to the background and ends its turn.
    private func stopWithTwoRunning(_ agent: Agent) {
        agent.send(.userPromptSubmit, source: "user")
        agent.send(.subagentStart, subagent: "a1")
        agent.send(.subagentStart, subagent: "a2")
        agent.send(.stop)
    }

    @Test("The agent's Stop with two background subagents running waits for them; one Finished after its last turn")
    func oneFinished() async throws {
        let agent = try await agent()
        stopWithTwoRunning(agent)
        #expect(agent.pane.status == .waitingForAgents(2))
        #expect(agent.pane.statusWord == "waiting · 2 agents")
        #expect(agent.project.counts.waiting == 1)
        #expect(agent.project.counts.working == 0)

        agent.send(.subagentStop, subagent: "a1")
        #expect(agent.pane.statusWord == "waiting · 1 agent")
        // Claude Code wakes the agent with the subagent's result; its next Stop still waits for a2.
        agent.send(.userPromptSubmit, source: "system")
        #expect(agent.pane.status == .working)
        agent.send(.stop)
        #expect(agent.pane.status == .waitingForAgents(1))

        agent.send(.subagentStop, subagent: "a2")
        agent.send(.userPromptSubmit, source: "system")
        agent.send(.stop)
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished"] })
        try await Task.sleep(for: .milliseconds(150))
        #expect(agent.posted == ["Finished"])
        #expect(agent.project.unseenEvent(of: agent.tab) == .done)
    }

    @Test("When the agent does not take up its last subagent's result, the tab is done with one Finished")
    func finishedWithoutWake() async throws {
        let agent = try await agent()
        stopWithTwoRunning(agent)
        agent.send(.subagentStop, subagent: "a1")
        agent.send(.subagentStop, subagent: "a2")
        #expect(agent.pane.status == .waitingForAgents(0))
        #expect(agent.posted.isEmpty)
        #expect(await eventually { agent.pane.status == .done })
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("A wait the agent's wake ended does not end a later one early")
    func earlierWaitEndsNothing() async throws {
        let agent = try await agent()
        agent.harness.store.agentWakeGrace = .seconds(1)
        agent.send(.userPromptSubmit, source: "user")
        agent.send(.subagentStart, subagent: "a1")
        agent.send(.stop)
        agent.send(.subagentStop, subagent: "a1")
        try await Task.sleep(for: .milliseconds(500))
        // Woken, it starts another background agent that is quick to finish.
        agent.send(.userPromptSubmit, source: "system")
        agent.send(.subagentStart, subagent: "a2")
        agent.send(.stop)
        agent.send(.subagentStop, subagent: "a2")
        // Past the first wait, before the second ends.
        try await Task.sleep(for: .milliseconds(750))
        #expect(agent.pane.status == .waitingForAgents(0))
        #expect(agent.posted.isEmpty)
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("A subagent's own events leave the tab's status alone; its question needs the user at once")
    func subagentQuestion() async throws {
        let agent = try await agent()
        stopWithTwoRunning(agent)
        agent.send(.preToolUse, subagent: "a1", tool: "Bash")
        agent.send(.postToolUse, subagent: "a1", tool: "Bash")
        #expect(agent.pane.status == .waitingForAgents(2))

        agent.send(.permissionRequest, subagent: "a2", tool: "Bash")
        #expect(agent.pane.status == .needsYou)
        #expect(await eventually { agent.posted == ["Waiting for your confirmation · Bash"] })
        // a1 stops while a2 asks: the question stays up.
        agent.send(.subagentStop, subagent: "a1")
        #expect(agent.pane.status == .needsYou)
        // Answered: a2 goes on, the tab waits for it again.
        agent.send(.postToolUse, subagent: "a2", tool: "Bash")
        #expect(agent.pane.status == .waitingForAgents(1))
        try await Task.sleep(for: .milliseconds(100))
        #expect(agent.posted == ["Waiting for your confirmation · Bash"])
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
            HookEvent(
                name: .postToolUse,
                sessionID: "s1",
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
        agent.send(.userPromptSubmit, source: "user")
        #expect(agent.pane.status == .working)
        agent.send(.stop)
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished"] })

        stopWithTwoRunning(agent)
        #expect(agent.pane.status == .waitingForAgents(2))
        agent.send(.sessionEnd)
        #expect(agent.pane.status == .idle)
        agent.send(.userPromptSubmit)
        agent.send(.stop)
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })
    }

    @Test("Rollups rank needs you over working over waiting over done; the dot word counts the agents")
    func rollup() {
        let waiting = AgentStatus.waitingForAgents(1)
        #expect(AgentStatus.rollup([.done, waiting]) == waiting)
        #expect(AgentStatus.rollup([waiting, .working, .done]) == .working)
        #expect(AgentStatus.rollup([waiting, .needsYou, .working]) == .needsYou)
        #expect(AgentStatus.rollup([waiting, .error]) == .error)
        #expect(waiting.isBusy)
        #expect(AgentStatus.waitingForAgents(3).word == "waiting · 3 agents")
    }

    @Test("A prompt Claude Code injects is told from the user's")
    func injectedPrompt() throws {
        func prompt(_ source: String?) throws -> HookEvent {
            var fields = #"{"hook_event_name":"UserPromptSubmit","session_id":"s1","prompt":"x""#
            if let source { fields += #","source":"\#(source)""# }
            return try HookEvent(json: Data((fields + "}").utf8))
        }
        #expect(try prompt("system").isInjectedPrompt)
        #expect(try !prompt("user").isInjectedPrompt)
        #expect(try !prompt("sdk").isInjectedPrompt)
        #expect(try !prompt(nil).isInjectedPrompt)
    }
}
