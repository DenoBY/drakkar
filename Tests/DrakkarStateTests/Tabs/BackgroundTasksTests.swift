import Darwin
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// The session Drakkar launches the agent with, which the hook inputs carry.
private let session = "6a0c8da4-5e7f-4c9d-8eb1-3f4a5b6c7d8e"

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

        /// Sends a hook input as Claude Code writes it, as the hook server read it at `date` when given.
        func post(_ json: String, at date: Date? = nil) throws {
            var event = try ClaudeHookEvent(json: Data(json.utf8), agentID: pane.agentID)
            event.receivedAt = date
            harness.store.handle(event)
        }

        /// Stops the clock the deadlines of background tasks go by, checked every 20 ms, for the test to move on.
        func moveTime() -> TaskClock {
            harness.clock.stop()
        }

        /// Has the agent's session registry list the agent's process `pid`, and waits until the pane has it.
        func listProcess(_ pid: Int32) async -> Bool {
            guard await harness.list([AgentPresence(pid: pid, sessionID: session)]) else { return false }
            return await eventually { pane.processID == pid }
        }

        /// Whether this Mac's host checks the agent's shells for servers.
        func checksShells() async -> Bool {
            await harness.hooks.engine.withLock { $0 }?.checksShells(ofAgent: pane.agentID) ?? false
        }

        /// The agent's background work as this Mac's host follows it, which alone checks its shells.
        func hostBackground() async -> AgentBackground? {
            await harness.hostTurn(of: pane)?.background
        }

        /// The bodies of the notifications posted so far.
        var posted: [String] { harness.notifier.posted.withLock { $0.map(\.body) } }
    }

    // `probe` finds servers in place of the fake that takes the commands it is told.
    private func agent(
        probe: (any ServerProbe)? = nil,
        wakeGrace: Duration = .milliseconds(50),
        settle: Duration = .zero,
        bindWindow: Duration = .seconds(60)
    ) async throws -> Agent {
        let harness = Harness(
            probe: probe,
            turns: .harness(
                wakeGrace: wakeGrace,
                probeInterval: .milliseconds(20),
                bindWindow: bindWindow,
                settle: settle,
                checkInterval: .milliseconds(20)
            )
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
        let stop = try ClaudeHookEvent(json: Data(Payload.stop(tasks).utf8))
        #expect(stop.backgroundAgents == ["a1"])
        #expect(stop.backgroundTasks == ["b1": .shell, "m1": .monitor, "w1": .workflow, "t1": .other])
        #expect(stop.backgroundCommands == ["b1": "Scripts/check.sh"])
        #expect(try ClaudeHookEvent(json: Data(Payload.stop("[]").utf8)).backgroundTasks == [:])
        #expect(try ClaudeHookEvent(json: Data(Payload.stop(nil).utf8)).backgroundTasks == nil)
    }

    @Test("A Stop with a running shell waits for it, busy, its answer Finished; its wake-up ends with another")
    func shellWaits() async throws {
        let agent = try await agent()
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop(Payload.shells(["b1"])))
        #expect(agent.pane.status == .waiting(agents: 0, tasks: BackgroundTaskCounts(shells: 1)))
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        #expect(agent.pane.displayStatus.isBusy)
        #expect(agent.tab.closingInterrupts)
        // It keeps this Mac awake while it waits, as its host counts it.
        #expect(await eventually { await agent.harness.hostAwake()?.agents == 1 })
        // No hook tells of the shell's end: past the wake grace the agent still waits.
        try await Task.sleep(for: .milliseconds(150))
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        #expect(await eventually { agent.posted == ["Finished"] })
        #expect(agent.project.unseenEvent(of: agent.tab) == .done)

        // Claude Code wakes the agent with the shell's result; its turn ends with nothing in flight.
        try agent.post(Payload.wakeUp("b1"))
        #expect(agent.pane.status == .working)
        try agent.post(Payload.stop("[]"))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })
        #expect(await eventually { await agent.harness.hostAwake()?.agents == 0 })
    }

    @Test("A Stop with a session cron waits for it, its answer Finished; it fires, and a Stop without it is another")
    func cronWaits() async throws {
        let agent = try await agent()
        try agent.post(Payload.prompt("Say bye at 22:59"))
        try agent.post(Payload.stop("[]", crons: [("c1", "say bye")]))
        #expect(agent.pane.status == .waiting(agents: 0, tasks: BackgroundTaskCounts(crons: 1)))
        #expect(agent.pane.statusWord == "waiting · 1 cron")
        #expect(agent.pane.displayStatus.isBusy)
        try await Task.sleep(for: .milliseconds(150))
        #expect(agent.pane.statusWord == "waiting · 1 cron")
        #expect(await eventually { agent.posted == ["Finished"] })
        #expect(agent.project.unseenEvent(of: agent.tab) == .done)

        // Claude Code submits the cron's prompt as if typed; the one-shot cron is gone from the next list.
        try agent.post(Payload.prompt("say bye"))
        #expect(agent.pane.status == .working)
        try agent.post(Payload.stop("[]"))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })
    }

    @Test("Crons count with the shells; a recurring one holds after each fire; the user's prompt keeps them")
    func recurringCrons() async throws {
        let agent = try await agent()
        try agent.post(Payload.prompt("/loop 30m say hi"))
        try agent.post(Payload.stop(Payload.shells(["b1"]), crons: [("c1", "say hi"), ("c2", "say bye")]))
        #expect(agent.pane.statusWord == "waiting · 1 shell · 2 crons")
        #expect(await eventually { agent.posted == ["Finished"] })
        try agent.post(Payload.prompt("say hi"))
        try agent.post(Payload.stop("[]", crons: [("c1", "say hi")]))
        #expect(agent.pane.statusWord == "waiting · 1 cron")
        await agent.harness.noticesTold()
        #expect(agent.posted == ["Finished"])
        // The user's prompt leaves the cron due; the next list tells.
        try agent.post(Payload.prompt("Anything new?"))
        #expect(agent.pane.subagents.taskCounts == BackgroundTaskCounts(crons: 1))
        try agent.post(Payload.stop("[]", crons: [("c1", "say hi")]))
        #expect(agent.pane.statusWord == "waiting · 1 cron")
        try agent.post(#"{"hook_event_name":"SessionEnd",\#(Payload.common),"reason":"other"}"#)
        #expect(agent.pane.subagents.taskCounts.isEmpty)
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
        #expect(await eventually { agent.posted == ["Finished"] })

        try agent.post(Payload.wakeUp("a1"))
        try agent.post(Payload.stop("[\(shell)]"))
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        try agent.post(Payload.wakeUp("b1"))
        try agent.post(Payload.stop("[]"))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })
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

    @Test("The agent's monitor with a time limit holds it until its deadline: then done with no second Finished")
    func monitorDeadline() async throws {
        let agent = try await agent()
        let clock = agent.moveTime()
        try agent.post(Payload.prompt())
        try agent.post(Payload.monitor("m1", timeoutMs: 600_000), at: clock.date)
        try agent.post(Payload.stop(Payload.shells(["m1"])))
        #expect(agent.pane.statusWord == "waiting · 1 monitor")
        try await Task.sleep(for: .milliseconds(100))
        #expect(agent.pane.statusWord == "waiting · 1 monitor")

        // Its limit is up, but Claude Code may still be waking the agent with its notice.
        clock.date += 601
        try await Task.sleep(for: .milliseconds(100))
        #expect(agent.pane.statusWord == "waiting · 1 monitor")
        #expect(await eventually { agent.posted == ["Finished"] })

        clock.date += 60
        #expect(await eventually { agent.pane.status == .done })
        await agent.harness.noticesTold()
        #expect(agent.posted == ["Finished"])
        #expect(await eventually { await agent.harness.hostAwake()?.agents == 0 })
    }

    @Test(
        "The agent's own monitor past its deadline waits for the wake; woken, its Stop ends the turn with a Finished"
    )
    func monitorDeadlineWakes() async throws {
        // The wake comes as soon as the test sees the wait; a loaded run may take a minute to look.
        let agent = try await agent(wakeGrace: .seconds(3600))
        let clock = agent.moveTime()
        try agent.post(Payload.prompt())
        try agent.post(Payload.monitor("m1", timeoutMs: 600_000), at: clock.date)
        try agent.post(Payload.stop(Payload.shells(["m1"])))
        #expect(agent.pane.statusWord == "waiting · 1 monitor")

        clock.date += 700
        #expect(await eventually { agent.pane.status == .waiting(agents: 0) })
        #expect(await eventually { agent.posted == ["Finished"] })
        // Claude Code wakes the agent with the monitor's end.
        try agent.post(Payload.wakeUp("m1"))
        #expect(agent.pane.status == .working)
        try agent.post(Payload.stop("[]"))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })
        try await Task.sleep(for: .milliseconds(100))
        #expect(agent.posted == ["Finished", "Finished"])
    }

    @Test("A task with no time limit waits as before however long it runs; one with a limit waits for the rest")
    func noDeadlineWaits() async throws {
        let agent = try await agent()
        let clock = agent.moveTime()
        try agent.post(Payload.prompt())
        try agent.post(Payload.monitor("m1", timeoutMs: 600_000), at: clock.date)
        try agent.post(Payload.monitor("m2", timeoutMs: nil), at: clock.date)
        try agent.post(Payload.stop(Payload.shells(["m1", "m2", "b1"])))
        #expect(agent.pane.statusWord == "waiting · 1 shell · 2 monitors")

        clock.date += 3600
        #expect(await eventually { agent.pane.statusWord == "waiting · 1 shell · 1 monitor" })
        try await Task.sleep(for: .milliseconds(100))
        #expect(agent.pane.statusWord == "waiting · 1 shell · 1 monitor")
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("A Stop before the deadline goes as before: the wake ends the turn, and the deadline adds no notice")
    func stopBeforeDeadline() async throws {
        let agent = try await agent()
        let clock = agent.moveTime()
        try agent.post(Payload.prompt())
        try agent.post(Payload.monitor("m1", timeoutMs: 600_000), at: clock.date)
        try agent.post(Payload.stop(Payload.shells(["m1"])))
        #expect(await eventually { agent.posted == ["Finished"] })
        try agent.post(Payload.wakeUp("m1"))
        try agent.post(Payload.stop(Payload.shells(["m1"])))
        #expect(agent.pane.statusWord == "waiting · 1 monitor")
        try agent.post(Payload.wakeUp("m1"))
        try agent.post(Payload.stop("[]"))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })

        clock.date += 3600
        try await Task.sleep(for: .milliseconds(100))
        #expect(agent.pane.status == .done)
        #expect(agent.posted == ["Finished", "Finished"])
    }

    @Test("Claude Code's own housekeeping in the list is not waited for: the agent is done")
    func housekeepingNotCounted() async throws {
        let agent = try await agent()
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop(#"[{"id":"d1","type":"dream","status":"running","description":"dreaming"}]"#))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("Claude Code's watches of a published artifact are not background tasks; the agent is done")
    func artifactWatchNotCounted() async throws {
        let watches = """
            [{"id":"s1","type":"monitor","status":"running","description":"live updates for artifact canvas (running)"},
            {"id":"s2","type":"monitor","status":"running","description":"presence on artifact canvas"}]
            """
        #expect(try ClaudeHookEvent(json: Data(Payload.stop(watches).utf8)).backgroundTasks == [:])

        let agent = try await agent()
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop(watches))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("Next to artifact watches, an MCP monitor, a websocket monitor and a shell are counted")
    func artifactWatchWithRealTasks() throws {
        let tasks = """
            [{"id":"s1","type":"monitor","status":"running","description":"live updates for artifact canvas (running)"},
            {"id":"m1","type":"monitor","status":"running","description":"live updates for artifact canvas",
            "server":"logs","tool":"tail"},
            {"id":"s2","type":"monitor","status":"running","description":"deploy events"},
            {"id":"b1","type":"shell","status":"running","description":"checks","command":"make"}]
            """
        let stop = try ClaudeHookEvent(json: Data(Payload.stop(tasks).utf8))
        #expect(stop.backgroundTasks == ["m1": .monitor, "s2": .monitor, "b1": .shell])
    }

    @Test("The user's prompt while a shell runs forgets it; the next Stop's list brings it back")
    func userPromptForgets() async throws {
        let agent = try await agent()
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop(Payload.shells(["b1"])))
        #expect(await eventually { agent.posted == ["Finished"] })
        try agent.post(Payload.prompt("and also this"))
        #expect(agent.pane.subagents.tasks.isEmpty)
        try agent.post(Payload.stop(Payload.shells(["b1"])))
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })
    }

    @Test("A shell that serves is not waited for: the agent is done with one Finished, and so is its next turn")
    func serverNotWaited() async throws {
        let agent = try await agent()
        agent.harness.serverProbe.serving.withLock { $0 = ["npm run dev"] }
        #expect(await agent.listProcess(4242))
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop("[\(Payload.shell("b1", "npm run dev"))]"))
        #expect(await eventually { agent.pane.status == .done })
        #expect(agent.harness.serverProbe.asked.withLock { $0.first } == 4242)
        #expect(await eventually { agent.posted == ["Finished"] })
        #expect(agent.project.unseenEvent(of: agent.tab) == .done)
        #expect(await eventually { await agent.harness.hostAwake()?.agents == 0 })
        #expect(await eventually { await !agent.checksShells() })

        // The server still runs at the next turn's end: done at once, with nothing left to check.
        try agent.post(Payload.prompt("and the docs"))
        try agent.post(Payload.stop("[\(Payload.shell("b1", "npm run dev"))]"))
        #expect(agent.pane.status == .done)
        #expect(await eventually { await agent.harness.hostTurn(of: agent.pane)?.status == .done })
        #expect(await !agent.checksShells())
    }

    @Test(
        "A shell serves once it listens through serverSettle; one that listens for a moment, as tests do, is waited for"
    )
    func serverSettles() async throws {
        let agent = try await agent(settle: .seconds(1))
        // The time the checks go by stands still unless the test moves it: under load a check may come late.
        let clock = agent.harness.probeClock.stop()
        let probe = agent.harness.serverProbe
        let checks = { probe.asked.withLock { $0.count } }
        probe.serving.withLock { $0 = ["Scripts/check.sh"] }
        #expect(await agent.listProcess(4242))
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop("[\(Payload.shell("b1", "Scripts/check.sh"))]"))
        #expect(await eventually { await agent.hostBackground()?.listeningSince["b1"] != nil })
        probe.serving.withLock { $0 = [] }
        #expect(await eventually { await agent.hostBackground()?.listeningSince["b1"] == nil })
        clock.now += .seconds(2)
        let before = checks()
        #expect(await eventually { checks() >= before + 2 })
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        #expect(await eventually { agent.posted == ["Finished"] })

        probe.serving.withLock { $0 = ["Scripts/check.sh"] }
        #expect(await eventually { await agent.hostBackground()?.listeningSince["b1"] != nil })
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        clock.now += .seconds(1)
        #expect(await eventually { agent.pane.status == .done })
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("A shell that listens on a port of its own while it works, as a check whose tests serve, is waited for")
    func busyListenerIsNoServer() async throws {
        let agent = try await agent(settle: .seconds(1))
        // The time the checks go by stands still unless the test moves it: under load a check may come late.
        let clock = agent.harness.probeClock.stop()
        let probe = agent.harness.serverProbe
        let checks = { probe.asked.withLock { $0.count } }
        probe.serving.withLock { $0 = ["Scripts/check.sh"] }
        probe.working.withLock { $0 = ["Scripts/check.sh"] }
        #expect(await agent.listProcess(4242))
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop("[\(Payload.shell("b1", "Scripts/check.sh"))]"))
        #expect(await eventually { await agent.hostBackground()?.listeningSince["b1"] != nil })
        // Past serverSettle, two more checks: the second starts once the first, which found it at work, was taken.
        clock.now += .seconds(2)
        var before = checks()
        #expect(await eventually { checks() >= before + 2 })
        #expect(await agent.hostBackground()?.servers == [])
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        #expect(await eventually { agent.posted == ["Finished"] })

        // It idles, listening: a server once a check found it quiet and serverSettle passed.
        probe.working.withLock { $0 = [] }
        before = checks()
        #expect(await eventually { checks() >= before + 2 })
        clock.now += .seconds(2)
        #expect(await eventually { agent.pane.status == .done })
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("A server with a shell that is not one: waiting · 1 shell until Claude Code wakes the agent with its result")
    func serverAndShell() async throws {
        let agent = try await agent()
        agent.harness.serverProbe.serving.withLock { $0 = ["npm run dev"] }
        #expect(await agent.listProcess(4242))
        let server = Payload.shell("b1", "npm run dev")
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop("[\(server),\(Payload.shell("b2", "npm test"))]"))
        #expect(await eventually { agent.pane.subagents.servers == ["b1"] })
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        try await Task.sleep(for: .milliseconds(150))
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        #expect(await eventually { agent.posted == ["Finished"] })

        try agent.post(Payload.wakeUp("b2"))
        try agent.post(Payload.stop("[\(server)]"))
        #expect(agent.pane.status == .done)
        #expect(await eventually { agent.posted == ["Finished", "Finished"] })
    }

    @Test("Tests that listen on a port the system gave them are no server: waiting · 1 shell")
    func testsListeningAreNoServer() async throws {
        let probe = CountedProbe(DarwinServerProbe())
        let agent = try await agent(probe: probe)
        let tests =
            #"/usr/bin/python3 -c 'import socket, time; s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(); print("listening", flush=True); time.sleep(60)'; echo tests"#
        let output = Pipe()
        let shell = try Self.runInBackground(tests, output: output)
        defer { Self.end(shell.processIdentifier) }
        #expect(await agent.listProcess(getpid()))
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop(try Payload.shellList("b1", tests)))
        var lines = output.fileHandleForReading.bytes.lines.makeAsyncIterator()
        #expect(try await lines.next() == "listening")
        // Two more checks: the second starts once the first, which found python listening, was taken.
        let before = probe.checks
        #expect(await eventually { probe.checks >= before + 2 })
        #expect(await agent.hostBackground()?.servers == [])
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        #expect(agent.pane.subagents.servers.isEmpty)
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    @Test("A server on a port of its own, under the agent's process, is no wait: done with one Finished")
    func serverOnItsPortIsDone() async throws {
        let agent = try await agent(probe: DarwinServerProbe())
        // Takes the first port no other test has bound.
        let server = """
            /usr/bin/python3 -c 'import socket, time
            s = socket.socket()
            for p in range(19000, 20000):
                try:
                    s.bind(("127.0.0.1", p)); break
                except OSError:
                    pass
            s.listen(); time.sleep(60)'
            """
        let shell = try Self.runInBackground(server)
        defer { Self.end(shell.processIdentifier) }
        #expect(await agent.listProcess(getpid()))
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop(try Payload.shellList("b1", server)))
        #expect(await eventually { agent.pane.status == .done })
        #expect(await eventually { agent.posted == ["Finished"] })
    }

    /// Runs `command` in the background as Claude Code's Bash tool does: in a shell whose `-c` script
    /// `eval`s it single-quoted.
    private static func runInBackground(_ command: String, output: Pipe? = nil) throws -> Process {
        let quoted = "'" + command.replacing("'", with: #"'"'"'"#) + "'"
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/zsh")
        shell.arguments = ["-c", "eval \(quoted) < /dev/null && pwd -P >| /dev/null"]
        if let output { shell.standardOutput = output }
        try shell.run()
        return shell
    }

    /// Ends `pid` and every process under it.
    private static func end(_ pid: Int32) {
        var buffer = [pid_t](repeating: 0, count: 64)
        let count = buffer.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        for child in buffer.prefix(Int(max(count, 0))) where child > 0 { end(child) }
        kill(pid, SIGKILL)
    }

    @Test("A server that binds after the Stop, of an agent the registry lists late, is found by a later check")
    func serverBindsLate() async throws {
        let agent = try await agent()
        let probe = agent.harness.serverProbe
        try agent.post(Payload.prompt())
        try agent.post(Payload.stop("[\(Payload.shell("b1", "rails s"))]"))
        try await Task.sleep(for: .milliseconds(60))
        // No pid of the agent's process yet: nothing to look under.
        #expect(probe.asked.withLock { $0.isEmpty })
        #expect(await agent.listProcess(4242))
        #expect(await eventually { probe.asked.withLock { $0.count } >= 2 })
        #expect(agent.pane.statusWord == "waiting · 1 shell")

        probe.serving.withLock { $0 = ["rails s"] }
        #expect(await eventually { agent.pane.status == .done })
        #expect(await eventually { agent.posted == ["Finished"] })
        let checks = probe.asked.withLock { $0.count }
        try await Task.sleep(for: .milliseconds(100))
        #expect(probe.asked.withLock { $0.count } == checks)
    }

    @Test("A shell that binds no port within the bind window is not checked again; a new shell is")
    func probeGivesUp() async throws {
        let bindWindow = Duration.milliseconds(100)
        let agent = try await agent(bindWindow: bindWindow)
        let probe = agent.harness.serverProbe
        #expect(await agent.listProcess(4242))
        try agent.post(Payload.prompt())
        let tests = Payload.shell("b1", "Scripts/check.sh")
        try agent.post(Payload.stop("[\(tests)]"))
        #expect(await eventually { probe.asked.withLock { !$0.isEmpty } ? await !agent.checksShells() : false })
        // How many checks fit in the window depends on the machine's load; only the ones after it count.
        let checks = probe.asked.withLock { $0.count }
        #expect(checks >= 1)
        try await Task.sleep(for: .milliseconds(150))
        #expect(probe.asked.withLock { $0.count } == checks)
        #expect(agent.pane.statusWord == "waiting · 1 shell")

        // A server started later is checked; the given-up shell is not asked about again.
        probe.serving.withLock { $0 = ["npm run dev"] }
        try agent.post(Payload.stop("[\(tests),\(Payload.shell("b2", "npm run dev"))]"))
        #expect(await eventually { agent.pane.subagents.servers == ["b2"] })
        #expect(agent.pane.statusWord == "waiting · 1 shell")
        let background = try #require(await agent.hostBackground())
        #expect(background.shellsToProbe(at: .now, within: bindWindow).isEmpty)
    }

    @Test("The words count each kind; workspaces come last")
    func words() {
        let tasks = BackgroundTaskCounts(shells: 2, monitors: 1, workflows: 1, crons: 2, others: 3)
        #expect(
            AgentStatus.waiting(agents: 1, tasks: tasks, workspaces: 2).word
                == "waiting · 1 agent · 2 shells · 1 monitor · 1 workflow · 2 crons · 3 tasks · 2 workspaces"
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
        #""session_id":"\#(session)","transcript_path":"/tmp/s1.jsonl","cwd":"/tmp/repo","permission_mode":"default""#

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

    /// The `background_tasks` entry of running shell `id`, which runs `command`.
    static func shell(_ id: String, _ command: String) -> String {
        #"{"id":"\#(id)","type":"shell","status":"running","description":"Task \#(id)","command":"\#(command)"}"#
    }

    /// A `background_tasks` list of running shell `id` alone, whose `command` may hold quotes and newlines.
    static func shellList(_ id: String, _ command: String) throws -> String {
        let entry = ["id": id, "type": "shell", "status": "running", "description": "Task \(id)", "command": command]
        return String(bytes: try JSONSerialization.data(withJSONObject: [entry]), encoding: .utf8) ?? "[]"
    }

    /// The agent's `PostToolUse` of a `Monitor` call that follows a log as task `id`, persistent without
    /// `timeoutMs`.
    static func monitor(_ id: String, timeoutMs: Int?) -> String {
        let limit = timeoutMs.map { #""timeoutMs":\#($0),"persistent":false"# } ?? #""timeoutMs":0,"persistent":true"#
        let asked = timeoutMs.map { #""timeout_ms":\#($0)"# } ?? #""persistent":true"#
        return #"{"hook_event_name":"PostToolUse",\#(common),"tool_name":"Monitor","#
            + #""tool_input":{"command":"tail -f app.log","description":"app log",\#(asked)},"#
            + #""tool_response":{"taskId":"\#(id)",\#(limit)}}"#
    }

    /// A `Stop` whose `background_tasks` is `tasks`, or has none, with the session crons `crons` by id and
    /// prompt.
    static func stop(_ tasks: String?, crons: [(id: String, prompt: String)] = []) -> String {
        let entries = crons.map {
            #"{"id":"\#($0.id)","schedule":"*/30 * * * *","recurring":true,"prompt":"\#($0.prompt)"}"#
        }
        let cronList = "[" + entries.joined(separator: ",") + "]"
        let list = tasks.map { #","background_tasks":\#($0),"session_crons":\#(cronList)"# } ?? ""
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

@MainActor
@Test("The status word comes apart into the word and the background work; starting and leaving have no work")
func statusWordParts() {
    let folder = URL(filePath: "/tmp/repo", directoryHint: .isDirectory)
    func pane(_ change: (PaneModel) -> Void) -> PaneModel {
        let pane = PaneModel(kind: .claude, directory: folder)
        change(pane)
        return pane
    }
    func expect(_ pane: PaneModel, _ word: String, _ background: String?, _ whole: String) {
        #expect(pane.statusParts.word == word)
        #expect(pane.statusParts.background == background)
        #expect(pane.statusWord == whole)
    }
    let shell = BackgroundTaskCounts(shells: 1)
    let waiting = AgentStatus.waiting(agents: 1, tasks: shell, workspaces: 2)
    expect(pane { $0.status = .working }, "working", nil, "working")
    expect(pane { $0.status = .waiting(agents: 2) }, "waiting", "2 agents", "waiting · 2 agents")
    expect(pane { $0.status = .waiting(agents: 0, tasks: shell) }, "waiting", "1 shell", "waiting · 1 shell")
    expect(
        pane { $0.status = waiting },
        "waiting",
        "1 agent · 1 shell · 2 workspaces",
        "waiting · 1 agent · 1 shell · 2 workspaces"
    )
    expect(pane { $0.status = .waiting(agents: 0) }, "waiting", nil, "waiting")
    expect(
        pane {
            $0.status = waiting
            $0.isStarting = true
        },
        "starting",
        nil,
        "starting"
    )
    expect(
        pane {
            $0.status = waiting
            $0.launch.failure = .now
        },
        "not started",
        nil,
        "not started"
    )
    expect(
        pane {
            $0.status = waiting
            $0.launch.unready = .notFound(configuredPath: nil, lookup: "command -v claude")
        },
        AgentStatus.notFound.word,
        nil,
        AgentStatus.notFound.word
    )
}

/// A probe that counts its checks.
private final class CountedProbe: ServerProbe, Sendable {
    private let probe: any ServerProbe
    private let count = Mutex(0)

    init(_ probe: any ServerProbe) {
        self.probe = probe
    }

    /// How many checks started.
    var checks: Int { count.withLock { $0 } }

    func activity(of commands: [String: String], under pid: Int32) async -> [String: ShellActivity] {
        count.withLock { $0 += 1 }
        return await probe.activity(of: commands, under: pid)
    }
}
