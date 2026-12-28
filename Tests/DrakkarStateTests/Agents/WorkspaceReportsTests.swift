import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

private let clearedSession = "2b8d4f60-1a3c-4e5f-8a7b-9c0d1e2f3a4b"
private let nextSession = "3c9e5a71-2b4d-4f6a-9b8c-0d1e2f3a4b5c"
private let strangerSession = "4daf6b82-3c5e-4a7b-8c9d-1e2f3a4b5c6d"

/// The reports of the workspaces an agent created with `create_workspaces`: kept when a child's work
/// ends, handed to the agent's waiting `Stop` hook, told at the start of a resumed session and shown by
/// `workspace_status`.
@MainActor
@Suite("Workspace reports", .hangGuard)
struct WorkspaceReportsTests {
    /// A claude tab on the main checkout, its agent working on session `s1`.
    private struct Creator {
        let harness: Harness
        let project: ProjectStore
        let tab: TabModel
        let pane: PaneModel
        /// The session Drakkar launched the creator's agent with.
        let session: String

        var store: AppStore { harness.store }

        func send(
            _ name: ClaudeHookEvent.Name,
            session: String? = nil,
            source: String? = nil,
            reason: String? = nil,
            message: String? = nil,
            error: String? = nil,
            shells: [String: String]? = nil,
            crons: [String: String] = [:],
            prompt: String? = nil,
            to pane: PaneModel? = nil
        ) {
            store.handle(
                ClaudeHookEvent(
                    name: name,
                    sessionID: session ?? (pane ?? self.pane).hookSession,
                    agentID: (pane ?? self.pane).agentID,
                    toolName: name == .permissionRequest ? "Bash" : nil,
                    error: error,
                    errorDetails: error.map { "\($0) details" },
                    source: source,
                    reason: reason,
                    prompt: prompt,
                    lastAssistantMessage: message,
                    backgroundAgents: shells.map { _ in [] },
                    backgroundTasks: shells?.mapValues { _ in .shell },
                    backgroundCommands: shells,
                    sessionCrons: shells.map { _ in crons.map { .init(id: $0.key, prompt: $0.value) } }
                )
            )
        }

        /// Starts the wait of the creator's `Stop` hook, once it is held.
        func waitForReports() async -> Task<WorkspaceReportsAnswer?, Never> {
            let wait = Task { await harness.hooks.waitForReports(ofAgent: pane.agentID) }
            #expect(await eventually { store.agentRuns.waitsForReports(pane) })
            return wait
        }

        /// Wakes the creator with the reports its Stop hook was sent, as claude does once it read them: after this
        /// Mac's host told the window they went out, which a prompt played straight into the window would outrun.
        func wake() async {
            #expect(await eventually { pane.awaitedReportWake != nil })
            send(.userPromptSubmit, source: "system")
        }

        /// Has the agents' session registry list the process `pid` of the agent in `pane`, and waits until the pane
        /// has it.
        func listProcess(_ pid: Int32, of pane: PaneModel) async throws -> Bool {
            let session = try #require(pane.sessionID)
            guard await harness.list([AgentPresence(pid: pid, sessionID: session)]) else { return false }
            return await eventually { pane.processID == pid }
        }

        /// The text of `answer`, written to the hook as the server writes it.
        func sent(_ answer: WorkspaceReportsAnswer?) -> String? {
            answer?.settle(true)
            return answer?.text
        }
    }

    /// A creator whose agents wake within the wake grace of `turns`, or within a minute when it has none.
    ///
    /// The test plays each wake as late as a loaded machine runs it, and Claude Code's own three seconds would lapse
    /// first there, ending the woken agent's work with its last message. Only the tests of a wake that does not come
    /// set a short one.
    private func creator(turns: AgentTurnTimings = .harness()) async throws -> Creator {
        var turns = turns
        if turns.wakeGrace == nil { turns.wakeGrace = .seconds(60) }
        let harness = Harness(turns: turns)
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        let session = try #require(pane.sessionID)
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
        harness.store.appWindows.isActive = false
        let creator = Creator(harness: harness, project: project, tab: tab, pane: pane, session: session)
        creator.send(.userPromptSubmit, source: "user")
        return creator
    }

    /// A child workspace's agent, working on its task, and the workspace's name in Drakkar's tools.
    private struct Child {
        let pane: PaneModel
        let name: String
    }

    /// Has the creator make child `name` and returns its agent.
    private func child(of creator: Creator, name: String = "form") async throws -> Child {
        let earlier = Set(creator.project.workspaces.map(\.path))
        let result = await AgentWorkspaceBroker(app: creator.store).call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": .string("Build the \(name)"), "name": .string(name), "type": "feature"]]],
            agentID: creator.pane.agentID
        )
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { creator.project.creations.pending.isEmpty })
        let workspace = try #require(creator.project.workspaces.first { !earlier.contains($0.path) })
        let pane = try #require(creator.project.tabs(for: workspace).first?.agentPane)
        #expect(await eventually { pane.command != nil })
        creator.send(.userPromptSubmit, source: "user", to: pane)
        return Child(pane: pane, name: creator.project.toolName(of: workspace))
    }

    private func report(_ text: String) -> String {
        WorkspaceReport.lead + "\n\n" + text
    }

    /// The report of a child that paused for its background work, with `text`, its last message.
    private func paused(_ child: Child, _ text: String) -> String {
        report(
            "Workspace \(child.name) is not finished: its agent ended its turn but waits for its background work, "
                + "and you get another report when it finishes:\n\(text)"
        )
    }

    /// Wakes the creator with what its Stop hook was sent and ends its turn: its next Stop waits again.
    private func takeUp(_ creator: Creator) async -> Task<WorkspaceReportsAnswer?, Never> {
        await creator.wake()
        creator.send(.stop)
        return await creator.waitForReports()
    }

    @Test("A child that pauses for its background work reports that turn at once and holds until its final one")
    func pausedChildHolds() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()

        creator.send(
            .stop,
            message: "I'll go on once check.sh ends.",
            shells: ["b1": "Scripts/check.sh"],
            to: child.pane
        )
        #expect(child.pane.statusWord == "waiting · 1 shell")
        #expect(creator.sent(await wait.value) == paused(child, "I'll go on once check.sh ends."))
        let entry = try #require((await creator.harness.hooks.reports()).values.first)
        #expect(entry.report.outcome == .waiting)
        // Still held, as by a child at work: the sidebar says the same.
        #expect(creator.pane.statusWord == "waiting · 1 workspace")

        let next = await takeUp(creator)
        #expect(creator.pane.statusWord == "waiting · 1 workspace")
        // The shell ended: Claude Code wakes the child, which finishes.
        creator.send(.userPromptSubmit, source: "system", to: child.pane)
        #expect(creator.pane.statusWord == "waiting · 1 workspace")
        creator.send(.stop, message: "All checks pass.", shells: [:], to: child.pane)
        #expect(creator.sent(await next.value) == report("Workspace \(child.name) finished:\nAll checks pass."))
        await creator.wake()
        creator.send(.stop)
        #expect(await eventually { creator.pane.displayStatus == .done })
    }

    @Test("A report names the child's session to reply to, as workspace_status does; one no process runs has none")
    func replyAddress() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        let session = try #require(child.pane.sessionID)
        let address = "uds:/tmp/cc-socks/4321.sock"
        let running = AgentPresence(pid: 4321, sessionID: session, status: .busy, name: "form-3a", address: address)
        #expect(await creator.harness.list([running]))
        #expect(await eventually { child.pane.processID == 4321 })

        creator.send(.stop, message: "Use v1 or v2?", to: child.pane)
        #expect(
            creator.sent(await wait.value)
                == report(
                    "Workspace \(child.name) finished:\nUse v1 or v2?\n\n"
                        + "To answer or correct it, message \"\(address)\" (session form-3a) with SendMessage.\n\n"
                        + "Don't reply only to acknowledge. If you don't know what the user wants, ask them."
                )
        )
        func status() async -> String {
            await AgentWorkspaceBroker(app: creator.store).call(
                tool: DrakkarMCPTools.workspaceStatus,
                arguments: ["workspace": .string(child.name)],
                agentID: creator.pane.agentID
            ).text
        }
        #expect(await status().contains(#""session":"form-3a""#))
        #expect(await status().contains(#""session_address":""#))

        #expect(await creator.harness.list([]))
        #expect(await eventually { await !status().contains(#""session""#) })
    }

    @Test("A child whose cron is due reports its turn at once, holds through each fire, and reports once it is gone")
    func cronChildHolds() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()

        let loop = ["c1": "check the deploy"]
        creator.send(.stop, message: "Looping.", shells: [:], crons: loop, to: child.pane)
        #expect(child.pane.statusWord == "waiting · 1 cron")
        #expect(creator.sent(await wait.value) == paused(child, "Looping."))
        let next = await takeUp(creator)

        // Each fire is a turn of the child's own: only its first pause woke the creator.
        creator.send(.userPromptSubmit, prompt: "check the deploy", to: child.pane)
        #expect(child.pane.status == .working)
        let message = "Still deploying."
        creator.send(.stop, message: message, shells: [:], crons: loop, to: child.pane)
        #expect(
            await eventually { (await creator.harness.hooks.reports()).values.first?.report.text == "Still deploying." }
        )
        #expect(creator.store.agentRuns.waitsForReports(creator.pane))
        #expect(creator.pane.holdingWorkspaces == 1)

        creator.send(.userPromptSubmit, prompt: "check the deploy", to: child.pane)
        creator.send(.stop, message: "Deployed.", shells: [:], to: child.pane)
        #expect(creator.sent(await next.value) == report("Workspace \(child.name) finished:\nDeployed."))
    }

    @Test("A pause report that came while the creator worked goes out at its Stop at once; the child still holds")
    func pausedWhileCreatorWorks() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(
            .stop,
            message: "Waiting for the build.",
            shells: ["b1": "make"],
            to: child.pane
        )
        #expect(await eventually { (await creator.harness.hooks.reports()).count == 1 })

        creator.send(.stop)
        let answer = await creator.harness.hooks.waitForReports(ofAgent: creator.pane.agentID)
        #expect(creator.sent(answer) == paused(child, "Waiting for the build."))
        let next = await takeUp(creator)
        // Paused again after its wake: its result says so, but only the first pause of this work wakes the creator.
        creator.send(.userPromptSubmit, source: "system", to: child.pane)
        creator.send(.stop, message: "Build is slow.", shells: ["b1": "make"], to: child.pane)
        #expect(
            await eventually { (await creator.harness.hooks.reports()).values.first?.report.text == "Build is slow." }
        )
        #expect(creator.store.agentRuns.waitsForReports(creator.pane))
        #expect(creator.pane.holdingWorkspaces == 1)
        creator.send(.userPromptSubmit, source: "system", to: child.pane)
        creator.send(.stop, message: "Built.", shells: [:], to: child.pane)
        #expect(creator.sent(await next.value) == report("Workspace \(child.name) finished:\nBuilt."))
    }

    @Test("A pause while the first one's answer is on its way goes out at the next Stop if that one never does")
    func pauseWhileFirstSending() async throws {
        let creator = try await creator(turns: .harness(wakeGrace: .seconds(60)))
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.stop, message: "Waiting for a.", shells: ["a": "test a"], to: child.pane)
        let answer = try #require(await wait.value)
        creator.send(.userPromptSubmit, source: "system", to: child.pane)
        creator.send(.stop, message: "Waiting for b.", shells: ["b": "test b"], to: child.pane)
        #expect(
            await eventually { (await creator.harness.hooks.reports()).values.first?.report.text == "Waiting for b." }
        )
        answer.settle(false)

        #expect(await eventually { (await creator.harness.hooks.reports()).values.first?.delivery == .pending })
        creator.send(.stop)
        let again = await creator.harness.hooks.waitForReports(ofAgent: creator.pane.agentID)
        #expect(creator.sent(again) == paused(child, "Waiting for b."))
    }

    @Test("A child woken twice by each of its three background tasks wakes its creator twice: first pause and end")
    func pausesWakeOnce() async throws {
        let creator = try await creator(turns: .harness(wakeGrace: .seconds(60)))
        let child = try await child(of: creator)
        creator.send(.stop)
        var wait = await creator.waitForReports()
        var wakes: [String] = []
        // Claude Code hands each task's result back twice, a hand-back and a task notification: a turn for each.
        let turns: [[String: String]] = [
            ["a": "test a", "b": "test b", "c": "test c"],
            ["b": "test b", "c": "test c"], ["b": "test b", "c": "test c"], ["c": "test c"], ["c": "test c"], [:],
        ]
        for (index, shells) in turns.enumerated() {
            if index > 0 { creator.send(.userPromptSubmit, source: "system", to: child.pane) }
            creator.send(.stop, message: "Turn \(index).", shells: shells, to: child.pane)
            #expect(
                await eventually {
                    (await creator.harness.hooks.reports()).values.first?.report.text == "Turn \(index)."
                }
            )
            // Answered, the wait is gone: the creator is woken and its next Stop waits again.
            guard !(await creator.harness.hooks.waitsForReports(ofAgent: creator.pane.agentID)) else { continue }
            wakes.append(creator.sent(await wait.value) ?? "")
            if !shells.isEmpty { wait = await takeUp(creator) }
        }
        #expect(wakes == [paused(child, "Turn 0."), report("Workspace \(child.name) finished:\nTurn 5.")])
    }

    @Test("A paused child whose claude exits without another turn releases its creator with an error")
    func pausedChildExits() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        #expect(await eventually { child.pane.command != nil })
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.stop, message: "Paused.", shells: ["b1": "make"], to: child.pane)
        #expect(creator.sent(await wait.value) == paused(child, "Paused."))
        let next = await takeUp(creator)

        creator.project.panePrograms.paneExited(child.pane, code: 1)
        #expect(
            creator.sent(await next.value) == report("Workspace \(child.name) ended in error, with no final message.")
        )
        // Woken with the error, it waits for nothing more: its turn ends in error.
        await creator.wake()
        creator.send(.stop)
        #expect(await eventually { creator.pane.displayStatus == .error })
    }

    @Test("A paused child whose tab is closed releases its creator with its stop")
    func pausedChildClosed() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.stop, message: "Paused.", shells: ["b1": "make"], to: child.pane)
        #expect(creator.sent(await wait.value) == paused(child, "Paused."))
        let next = await takeUp(creator)

        let tab = try #require(creator.project.tabs.first { $0.panes[child.pane.id] != nil })
        creator.project.tabState.removeTab(tab)
        #expect(
            creator.sent(await next.value)
                == report("Workspace \(child.name) ended in error:\n\(WorkspaceWork.stoppedNote)")
        )
    }

    @Test("A paused child whose shell turns out to serve finishes without another turn, with a final report")
    func pausedChildServes() async throws {
        let creator = try await creator(turns: .harness(probeInterval: .milliseconds(20)))
        let child = try await child(of: creator)
        #expect(try await creator.listProcess(4242, of: child.pane))
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.stop, message: "Paused.", shells: ["b1": "npm run dev"], to: child.pane)
        #expect(creator.sent(await wait.value) == paused(child, "Paused."))
        let next = await takeUp(creator)

        creator.harness.serverProbe.serving.withLock { $0 = ["npm run dev"] }
        #expect(creator.sent(await next.value) == report("Workspace \(child.name) finished, with no final message."))
        #expect((await creator.harness.hooks.reports()).values.first?.report.outcome == .done)
    }

    @Test("A child whose check listens on a port for a moment, as its tests do, still holds its creator")
    func checkWithTestServer() async throws {
        let creator = try await creator(turns: .harness(probeInterval: .milliseconds(20), settle: .seconds(1)))
        // The time the checks go by stands still unless the test moves it: under load a check may come late.
        let clock = creator.harness.probeClock.stop()
        let child = try await child(of: creator)
        #expect(try await creator.listProcess(4242, of: child.pane))
        creator.send(.stop)
        let wait = await creator.waitForReports()
        let probe = creator.harness.serverProbe
        probe.serving.withLock { $0 = ["Scripts/check.sh"] }
        creator.send(
            .stop,
            message: "I'll go on once check.sh ends.",
            shells: ["b1": "Scripts/check.sh"],
            to: child.pane
        )
        #expect(creator.sent(await wait.value) == paused(child, "I'll go on once check.sh ends."))
        let next = await takeUp(creator)
        // Only this Mac's host checks the shells.
        let listening = { await creator.harness.hostTurn(of: child.pane)?.background.listeningSince["b1"] }
        #expect(await eventually { await listening() != nil })
        probe.serving.withLock { $0 = [] }
        #expect(await eventually { await listening() == nil })
        clock.now += .seconds(2)
        let checks = probe.asked.withLock { $0.count }
        #expect(await eventually { probe.asked.withLock { $0.count } >= checks + 2 })
        #expect(child.pane.statusWord == "waiting · 1 shell")
        #expect(creator.store.agentRuns.waitsForReports(creator.pane))

        creator.send(.userPromptSubmit, source: "system", to: child.pane)
        creator.send(.stop, message: "All checks pass.", shells: [:], to: child.pane)
        #expect(creator.sent(await next.value) == report("Workspace \(child.name) finished:\nAll checks pass."))
    }

    @Test("The waiting Stop hook gets the child's last message once it finishes, and nothing more after it")
    func childFinishWakes() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()

        creator.send(.stop, message: "Form built.\n\nAll 12 tests pass.", to: child.pane)
        #expect(
            creator.sent(await wait.value)
                == report("Workspace \(child.name) finished:\nForm built.\n\nAll 12 tests pass.")
        )
        // Delivered: the next Stop waits on, with nothing to answer, while the workspace lives. The host counts the
        // workspace's release after the wake, which a loaded host does after it opened that wait.
        await creator.wake()
        creator.send(.stop)
        let next = await creator.waitForReports()
        #expect(await eventually { creator.pane.displayStatus == .done })
        creator.send(.userPromptSubmit, source: "user")
        #expect(creator.sent(await next.value) == nil)
    }

    @Test("A workspace the user continues after its creator was let go holds it again and wakes it with its report")
    func continuedChildWakesCreator() async throws {
        let creator = try await creator(turns: .harness(wakeGrace: .seconds(60)))
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.stop, message: "Which colour?", to: child.pane)
        #expect(creator.sent(await wait.value) == report("Workspace \(child.name) finished:\nWhich colour?"))
        let next = await takeUp(creator)
        #expect(await eventually { creator.pane.displayStatus == .done })

        // The user answers the child: it works again and holds its creator, whose hook still waits.
        creator.send(.userPromptSubmit, source: "user", to: child.pane)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 workspace" })
        creator.send(.stop, message: "Blue it is.", to: child.pane)
        #expect(creator.sent(await next.value) == report("Workspace \(child.name) finished:\nBlue it is."))
        #expect(creator.pane.displayStatus == .waiting(agents: 0, workspaces: 1))
    }

    @Test("A creator whose hook's wait ends while a workspace holds it waits on, and that release ends its turn")
    func waitEndsWhileHeld() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        // The hook's time is up, or its connection drops.
        wait.cancel()
        #expect(await wait.value == nil)
        #expect(await eventually { !creator.store.agentRuns.waitsForReports(creator.pane) })
        #expect(creator.pane.displayStatus == .waiting(agents: 0, workspaces: 1))

        creator.send(.stop, message: "Form built.", to: child.pane)
        #expect(await eventually { creator.pane.displayStatus == .done })
        #expect(creator.project.unseenEvent(of: creator.tab) == .done)
    }

    @Test("A child the user interrupts reports so and wakes its creator; continued, it holds it again until its result")
    func interruptedChild() async throws {
        let creator = try await creator(turns: .harness(wakeGrace: .milliseconds(50)))
        let child = try await child(of: creator)
        // The registry's idle settles within the short grace; the wake with the report comes, however late a loaded
        // machine plays it.
        let engine = try #require(creator.harness.hooks.engine.withLock { $0 })
        await engine.setReportWakeGrace(.seconds(60))
        creator.send(.stop)
        let wait = await creator.waitForReports()
        // Esc in the child's tab: the registry makes it idle, and no Stop follows.
        let session = try #require(child.pane.sessionID)
        #expect(
            await creator.harness.list([
                AgentPresence(
                    pid: 4321,
                    sessionID: session,
                    status: .idle,
                    statusUpdatedAt: Date().addingTimeInterval(1)
                )
            ])
        )
        #expect(
            creator.sent(await wait.value)
                == report(
                    "Workspace \(child.name) is not finished: the user interrupted its agent, and you get another "
                        + "report if they continue it."
                )
        )
        let entry = try #require((await creator.harness.hooks.reports()).values.first)
        #expect(entry.report.outcome == .interrupted)

        let next = await takeUp(creator)
        creator.send(.userPromptSubmit, source: "user", to: child.pane)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 workspace" })
        // The creator shows the hold from before its wake until the next count: the host counts the child at work
        // again before its Stop, as the child's turn gives it the time in life.
        #expect(await eventually { await engine.isolated { $0.work.waits.count.children.contains(where: \.isBusy) } })
        creator.send(.stop, message: "Form built.", to: child.pane)
        #expect(creator.sent(await next.value) == report("Workspace \(child.name) finished:\nForm built."))
    }

    @Test("A creator stopped mid-turn is not held by a workspace continued later; its next Stop gets the report")
    func continuedChildWithoutWake() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop, message: "Which colour?", to: child.pane)
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })
        // Esc: the registry makes the creator idle mid-turn, with no Stop and so no hook waiting.
        let session = try #require(creator.pane.sessionID)
        #expect(
            await creator.harness.list([
                AgentPresence(
                    pid: 4321,
                    sessionID: session,
                    status: .idle,
                    statusUpdatedAt: Date().addingTimeInterval(1)
                )
            ])
        )
        #expect(await eventually { creator.pane.displayStatus == .idle })

        creator.send(.userPromptSubmit, source: "user", to: child.pane)
        #expect(await eventually { creator.pane.holdingWorkspaces == 1 })
        #expect(creator.pane.displayStatus == .idle)
        creator.send(.stop, message: "Blue it is.", to: child.pane)
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })

        creator.send(.userPromptSubmit, source: "user")
        creator.send(.stop)
        // A workspace's newer report takes the place of the one its creator never got.
        #expect(
            creator.sent(await creator.harness.hooks.waitForReports(ofAgent: creator.pane.agentID))
                == report("Workspace \(child.name) finished:\nBlue it is.")
        )
    }

    @Test("A child's SessionStart before its prompt keeps the creator's wait, which then gets the report")
    func childSessionStartKeepsWait() async throws {
        let creator = try await creator()
        let earlier = Set(creator.project.workspaces.map(\.path))
        let result = await AgentWorkspaceBroker(app: creator.store).call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": "Build the form", "name": "form", "type": "feature"]]],
            agentID: creator.pane.agentID
        )
        #expect(!result.isError, "\(result.text)")
        creator.send(.stop)
        let wait = await creator.waitForReports()
        #expect(await eventually { creator.project.creations.pending.isEmpty })
        let workspace = try #require(creator.project.workspaces.first { !earlier.contains($0.path) })
        let agent = try #require(creator.project.tabs(for: workspace).first?.agentPane)
        #expect(await eventually { agent.command != nil })

        creator.send(.sessionStart, source: "startup", to: agent)
        try await Task.sleep(for: .milliseconds(100))
        #expect(creator.store.agentRuns.waitsForReports(creator.pane))
        creator.send(.userPromptSubmit, source: "user", to: agent)
        creator.send(.stop, message: "Form built.", to: agent)
        let name = creator.project.toolName(of: workspace)
        #expect(creator.sent(await wait.value) == report("Workspace \(name) finished:\nForm built."))
    }

    @Test("A creation that ends while a count reads the list still holds its creator, with no report of its child")
    func creationEndsMidCount() async throws {
        let creator = try await creator()
        let engine = try #require(creator.harness.hooks.engine.withLock { $0 })
        let made = Latch()
        creator.harness.worktrees.duringCreate.withLock { $0 = { await made.wait() } }
        let earlier = Set(creator.project.workspaces.map(\.path))
        let create = Task {
            await AgentWorkspaceBroker(app: creator.store).call(
                tool: DrakkarMCPTools.createWorkspaces,
                arguments: ["tasks": [["task": "Build the form", "name": "form", "type": "feature"]]],
                agentID: creator.pane.agentID
            )
        }
        #expect(await eventually { creator.pane.holdingWorkspaces == 1 })
        // A count reads the creations, then the list, which holds it; the creation ends meanwhile.
        creator.harness.inventory.slowRead.holdNext()
        await engine.isolated { $0.work.scheduleCount(on: $0) }
        #expect(await eventually { creator.harness.inventory.slowRead.isHolding })
        made.open()
        #expect(await eventually { !engine.editScopes.creationsMade().values.contains { !$0.isOver } })
        creator.harness.inventory.slowRead.release()

        let result = await create.value
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { creator.project.creations.pending.isEmpty })
        let workspace = try #require(creator.project.workspaces.first { !earlier.contains($0.path) })
        let agent = try #require(creator.project.tabs(for: workspace).first?.agentPane)
        #expect(await eventually { agent.command != nil })
        creator.send(.userPromptSubmit, source: "user", to: agent)
        // The child never stopped holding: the Stop right after the creation waits, with nothing to report yet.
        creator.send(.stop)
        let wait = await creator.waitForReports()
        #expect(await creator.harness.hooks.reports().isEmpty)
        creator.send(.stop, message: "Form built.", to: agent)
        let name = creator.project.toolName(of: workspace)
        #expect(creator.sent(await wait.value) == report("Workspace \(name) finished:\nForm built."))
    }

    /// Has the agent in `pane` make workspace `name` and returns its agent, launched but not started yet.
    private func spawn(_ name: String, by pane: PaneModel, of creator: Creator) async throws -> PaneModel {
        let earlier = Set(creator.project.workspaces.map(\.path))
        let result = await AgentWorkspaceBroker(app: creator.store).call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": .string("Build the \(name)"), "name": .string(name), "type": "feature"]]],
            agentID: pane.agentID
        )
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { creator.project.creations.pending.isEmpty })
        let workspace = try #require(creator.project.workspaces.first { !earlier.contains($0.path) })
        let agent = try #require(creator.project.tabs(for: workspace).first?.agentPane)
        #expect(await eventually { agent.command != nil })
        return agent
    }

    @Test("A child whose own child finishes holds its creator until it is woken with that report and ends its turn")
    func nestedChildHoldsUntilWoken() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        let grandchild = try await spawn("grid", by: child.pane, of: creator)
        creator.send(.userPromptSubmit, source: "user", to: grandchild)
        creator.send(.stop, message: "Made grid, waiting.", to: child.pane)
        let childWait = Task { await creator.harness.hooks.waitForReports(ofAgent: child.pane.agentID) }
        #expect(await eventually { creator.store.agentRuns.waitsForReports(child.pane) })
        creator.send(.stop)
        let wait = await creator.waitForReports()

        creator.send(.stop, message: "Grid built.", to: grandchild)
        #expect(creator.sent(await childWait.value)?.contains("Grid built.") == true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(creator.store.agentRuns.waitsForReports(creator.pane))
        creator.send(.userPromptSubmit, source: "system", to: child.pane)
        creator.send(.stop, message: "Form built on the grid.", to: child.pane)
        #expect(creator.sent(await wait.value) == report("Workspace \(child.name) finished:\nForm built on the grid."))
    }

    @Test("A child whose task ends in its turn holds its creator for the wake with the task's result")
    func taskEndedInTurnHolds() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.store.handle(
            ClaudeHookEvent(
                name: .postToolUse,
                sessionID: child.pane.hookSession,
                agentID: child.pane.agentID,
                toolName: "Bash",
                startedTaskID: "b1"
            )
        )
        creator.send(.stop, message: "Tests started.", shells: [:], to: child.pane)
        try await Task.sleep(for: .milliseconds(100))
        #expect(child.pane.status == .waiting(agents: 0))
        #expect(creator.store.agentRuns.waitsForReports(creator.pane))
        creator.send(.userPromptSubmit, source: "system", to: child.pane)
        creator.send(.stop, message: "All tests pass.", shells: [:], to: child.pane)
        #expect(creator.sent(await wait.value) == report("Workspace \(child.name) finished:\nAll tests pass."))
    }

    @Test("A child whose task ends in its turn and that is not woken finishes after the grace")
    func taskEndedInTurnWithoutWake() async throws {
        let creator = try await creator(turns: .harness(wakeGrace: .milliseconds(100)))
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.store.handle(
            ClaudeHookEvent(
                name: .postToolUse,
                sessionID: child.pane.hookSession,
                agentID: child.pane.agentID,
                toolName: "Bash",
                startedTaskID: "b1"
            )
        )
        creator.send(.stop, message: "Read the tests' output.", shells: [:], to: child.pane)
        #expect(creator.sent(await wait.value) == report("Workspace \(child.name) finished:\nRead the tests' output."))
    }

    @Test("The report of a child deleted before the creator's Stop still reaches it")
    func deletedChildReportKept() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop, message: "Merged and done.", to: child.pane)
        #expect(await eventually { (await creator.harness.hooks.reports()).count == 1 })
        let workspace = try #require(creator.project.workspaces.first { $0.path == child.pane.directory })
        // Deleted: its worktree goes, which this Mac's host lists no more.
        creator.harness.worktrees.removed.withLock { _ = $0.insert(workspace.path.standardizedFileURL) }
        if let tab = creator.project.tab(of: child.pane) { creator.project.tabState.removeTab(tab) }
        creator.project.workspaces.removeAll { $0 === workspace }
        #expect(await eventually { (await creator.harness.hooks.reports()).keys.allSatisfy { $0.hasPrefix("gone:") } })

        creator.send(.stop)
        let answer = await creator.harness.hooks.waitForReports(ofAgent: creator.pane.agentID)
        #expect(creator.sent(answer) == report("Workspace \(child.name) finished:\nMerged and done."))
    }

    @Test("A child the registry makes idle before its Stop arrives still reports that Stop")
    func registryIdleBeforeStop() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        let session = try #require(child.pane.sessionID)
        #expect(
            await creator.harness.list([
                AgentPresence(
                    pid: 4321,
                    sessionID: session,
                    status: .idle,
                    statusUpdatedAt: Date().addingTimeInterval(1)
                )
            ])
        )
        #expect(await eventually { child.pane.status == .idle })
        // The count of the idle child, before its Stop.
        try await Task.sleep(for: .milliseconds(100))
        creator.send(.stop, message: "Form built.", to: child.pane)
        #expect(creator.sent(await wait.value) == report("Workspace \(child.name) finished:\nForm built."))
    }

    @Test("A child whose prompt does not come after its SessionStart stops holding its creator after the grace")
    func promptThatNeverComes() async throws {
        let creator = try await creator(turns: .harness(promptGrace: .milliseconds(100)))
        let agent = try await spawn("form", by: creator.pane, of: creator)
        // The hold is this Mac's host's word, which comes after the workspace: before it, a count of zero tells nothing.
        #expect(await eventually { creator.pane.holdingWorkspaces == 1 })
        creator.send(.sessionStart, source: "startup", to: agent)
        #expect(creator.pane.holdingWorkspaces == 1)
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })
        #expect(await eventually { !agent.isStarting })
    }

    @Test("A child that waits for the user has not finished: nothing is delivered until it does")
    func needsYouIsNotFinished() async throws {
        let creator = try await creator()
        let form = try await child(of: creator, name: "form")
        let search = try await child(of: creator, name: "search")
        creator.send(.stop)
        let wait = await creator.waitForReports()

        creator.send(.permissionRequest, to: form.pane)
        #expect(form.pane.displayStatus == .needsYou)
        creator.send(.stop, message: "Search works.", to: search.pane)
        // Search's report comes from a count that saw form's question too: that did not end form's work.
        #expect(creator.sent(await wait.value) == report("Workspace \(search.name) finished:\nSearch works."))
        #expect((await creator.harness.hooks.reports()).count == 1)

        let next = await creator.waitForReports()
        creator.send(.stop, message: "Done after asking.", to: form.pane)
        #expect(creator.sent(await next.value) == report("Workspace \(form.name) finished:\nDone after asking."))
    }

    @Test("A child that ends in error reports its last message and what failed")
    func failureOutcome() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()

        creator.send(.stopFailure, message: "Half done.", error: "server_error", to: child.pane)
        #expect(
            creator.sent(await wait.value)
                == report("Workspace \(child.name) ended in error:\nHalf done.\n\nError: server_error details")
        )
        let entry = try #require((await creator.harness.hooks.reports()).values.first)
        #expect(entry.report.outcome == .error)
    }

    @Test("A creator woken by the report of its child that ended in error ends that turn in error")
    func failureWakeEndsInError() async throws {
        let creator = try await creator(turns: .harness(wakeGrace: .seconds(60)))
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.stopFailure, message: "Half done.", error: "server_error", to: child.pane)
        #expect(creator.sent(await wait.value) != nil)
        // The window takes the host's facts of the answer and the failed child's release before the wake.
        #expect(await eventually { creator.pane.awaitedReportWake != nil && creator.pane.turn.hold.childFailedInTurn })

        creator.send(.userPromptSubmit, source: "system")
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })
        #expect(creator.pane.displayStatus == .working)
        creator.send(.stop)
        #expect(creator.pane.displayStatus == .error)
    }

    @Test("Reports that came while the creator worked go out together at its Stop, oldest first, once")
    func batched() async throws {
        let creator = try await creator()
        let form = try await child(of: creator, name: "form")
        let search = try await child(of: creator, name: "search")
        creator.send(.stop, message: "Search works.", to: search.pane)
        #expect(await eventually { (await creator.harness.hooks.reports()).count == 1 })
        creator.send(.stop, message: "Form built.", to: form.pane)
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })

        creator.send(.stop)
        let text = creator.sent(await creator.harness.hooks.waitForReports(ofAgent: creator.pane.agentID))
        #expect(
            text
                == report(
                    "Workspace \(search.name) finished:\nSearch works.\n\nWorkspace \(form.name) finished:\nForm built."
                )
        )
        let next = await takeUp(creator)
        creator.send(.userPromptSubmit, source: "user")
        #expect(creator.sent(await next.value) == nil)
    }

    @Test("The creator's next prompt ends its wait with nothing; the report waits for the next Stop")
    func newTurnEndsWait() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.userPromptSubmit, source: "user")
        #expect(creator.sent(await wait.value) == nil)
        #expect(!creator.store.agentRuns.waitsForReports(creator.pane))

        creator.send(.stop, message: "Form built.", to: child.pane)
        #expect(await eventually { (await creator.harness.hooks.reports()).count == 1 })
        creator.send(.stop)
        #expect(
            creator.sent(await creator.harness.hooks.waitForReports(ofAgent: creator.pane.agentID))
                == report("Workspace \(child.name) finished:\nForm built.")
        )
    }

    @Test("A second wait of the same agent ends the first with nothing")
    func newWaitEndsOld() async throws {
        let creator = try await creator()
        _ = try await child(of: creator)
        creator.send(.stop)
        let first = await creator.waitForReports()
        let second = Task { await creator.harness.hooks.waitForReports(ofAgent: creator.pane.agentID) }
        #expect(creator.sent(await first.value) == nil)
        #expect(await eventually { creator.store.agentRuns.waitsForReports(creator.pane) })
        second.cancel()
        #expect(creator.sent(await second.value) == nil)
        #expect(await eventually { !creator.store.agentRuns.waitsForReports(creator.pane) })
    }

    @Test("After /clear the reports reach the creator's new session: by its wait, or as missed at its start")
    func followsClear() async throws {
        let creator = try await creator()
        let form = try await child(of: creator, name: "form")
        let search = try await child(of: creator, name: "search")
        creator.send(.stop)
        creator.send(.sessionEnd, reason: "clear")
        creator.send(.sessionStart, session: clearedSession, source: "clear")
        #expect(creator.pane.sessionID == clearedSession)
        let wait = await creator.waitForReports()
        creator.send(.stop, message: "Form built.", to: form.pane)
        #expect(creator.sent(await wait.value) == report("Workspace \(form.name) finished:\nForm built."))

        // Search finishes while the creator works; a /clear then starts a session that gets it.
        creator.send(.userPromptSubmit, session: clearedSession, source: "user")
        creator.send(.stop, message: "Search works.", to: search.pane)
        #expect(
            await eventually { (await creator.harness.hooks.reports()).values.contains { $0.delivery == .pending } }
        )
        let context = await creator.harness.hooks.sessionStartContext(
            ofAgent: creator.pane.agentID,
            session: nextSession,
            reason: .clear
        )
        #expect(context == report("Workspace \(search.name) finished:\nSearch works."))
        #expect(
            await eventually { (await creator.harness.hooks.reports()).values.allSatisfy { $0.delivery == .delivered } }
        )
    }

    @Test("A creator resumed in a new pane after its tab closed gets the reports it missed at its session's start")
    func missedWhileClosed() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        creator.project.tabState.removeTab(creator.tab)
        creator.send(.stop, message: "Form built.", to: child.pane)
        #expect(await eventually { (await creator.harness.hooks.reports()).count == 1 })

        let resumed = try #require(creator.project.tabState.newTab(.claude).agentPane)
        // Placed with its start: the host knows its project from then on.
        #expect(await eventually { resumed.command != nil })
        let startup = await creator.harness.hooks.sessionStartContext(
            ofAgent: resumed.agentID,
            session: strangerSession,
            reason: .startup
        )
        #expect(startup == nil)
        let context = await creator.harness.hooks.sessionStartContext(
            ofAgent: resumed.agentID,
            session: creator.session,
            reason: .resume
        )
        #expect(context == report("Workspace \(child.name) finished:\nForm built."))
        let again = await creator.harness.hooks.sessionStartContext(
            ofAgent: resumed.agentID,
            session: creator.session,
            reason: .compact
        )
        #expect(again == nil)
    }

    @Test(
        "workspace_status and list_workspaces show the last report as result; read by the creator, it counts as given"
    )
    func resultField() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        let broker = AgentWorkspaceBroker(app: creator.store)
        let before = await broker.call(
            tool: DrakkarMCPTools.workspaceStatus,
            arguments: ["workspace": .string(child.name)],
            agentID: creator.pane.agentID
        )
        #expect(!before.text.contains("\"result\""), "\(before.text)")

        creator.send(.stop, message: "Form built.", to: child.pane)
        #expect(await eventually { (await creator.harness.hooks.reports()).count == 1 })
        let status = await broker.call(
            tool: DrakkarMCPTools.workspaceStatus,
            arguments: ["workspace": .string(child.name)],
            agentID: creator.pane.agentID
        )
        #expect(status.text.contains(#""result":{"outcome":"done","report":"Form built."}"#), "\(status.text)")
        let list = await broker.call(
            tool: DrakkarMCPTools.listWorkspaces,
            arguments: [:],
            agentID: creator.pane.agentID
        )
        #expect(list.text.contains(#""result":{"outcome":"done","report":"Form built."}"#), "\(list.text)")
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.userPromptSubmit, source: "user")
        #expect(creator.sent(await wait.value) == nil)
    }

    /// Has the agent of `child` run into the usage limit with `message`, used up until `resetsAt`.
    private func limit(_ creator: Creator, _ child: Child, message: String?, resetsAt: Date) {
        let usage = AgentUsage(fiveHour: AgentUsage.Limit(percent: 100, resetsAt: resetsAt))
        creator.store.playUsage(usage, ofAgent: child.pane.agentID)
        creator.send(.stopFailure, message: message, error: "rate_limit", to: child.pane)
    }

    @Test("A child at the usage limit reports it with its time, wakes no one, and goes out after the user's prompt")
    func limitAfterUsersPrompt() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        let reset = Date().addingTimeInterval(3600)
        limit(creator, child, message: "Half done.", resetsAt: reset)
        #expect(await eventually { (await creator.harness.hooks.reports()).values.first?.report.outcome == .limit })
        #expect((await creator.harness.hooks.reports()).values.first?.report.resetsAt == reset)
        #expect(await eventually { creator.pane.displayStatus == .limit(resetsAt: reset) })
        try await Task.sleep(for: .milliseconds(100))
        #expect(creator.store.agentRuns.waitsForReports(creator.pane))

        creator.send(.userPromptSubmit, source: "user")
        #expect(creator.sent(await wait.value) == nil)
        creator.send(.stop)
        let answer = await creator.harness.hooks.waitForReports(ofAgent: creator.pane.agentID)
        let phrase = UsageText.resetPhrase(reset, now: Date())
        #expect(
            creator.sent(answer) == report("Workspace \(child.name) hit the usage limit; it \(phrase):\nHalf done.")
        )
    }

    @Test("A child at the usage limit shows it to the tools: agent limit, the result's outcome, and when it resets")
    func limitInTools() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        limit(creator, child, message: "Half done.", resetsAt: Date().addingTimeInterval(3600))
        #expect(await eventually { (await creator.harness.hooks.reports()).count == 1 })
        creator.send(.userPromptSubmit, source: "user")
        let broker = AgentWorkspaceBroker(app: creator.store)
        let list = await broker.call(
            tool: DrakkarMCPTools.listWorkspaces,
            arguments: [:],
            agentID: creator.pane.agentID
        )
        #expect(list.text.contains(#""agent":"limit""#), "\(list.text)")
        let status = await broker.call(
            tool: DrakkarMCPTools.workspaceStatus,
            arguments: ["workspace": .string(child.name)],
            agentID: creator.pane.agentID
        )
        #expect(status.text.contains(#""outcome":"limit","report":"Half done.","resets_at":""#), "\(status.text)")
        #expect(status.text.contains(#""agent":"limit""#), "\(status.text)")
        #expect(status.text.components(separatedBy: #""resets_at":""#).count == 3, "\(status.text)")
        // Shown to the creator, it counts as given: its Stop after the user's prompt waits on.
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.userPromptSubmit, source: "user")
        #expect(creator.sent(await wait.value) == nil)
    }

    @Test("A child whose session ends before its prompt reports nothing; one whose tab is closed, its stop")
    func idleAndStopped() async throws {
        let creator = try await creator()
        let earlier = Set(creator.project.workspaces.map(\.path))
        let result = await AgentWorkspaceBroker(app: creator.store).call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": "Build the form", "name": "form", "type": "feature"]]],
            agentID: creator.pane.agentID
        )
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { creator.project.creations.pending.isEmpty })
        let workspace = try #require(creator.project.workspaces.first { !earlier.contains($0.path) })
        let tab = try #require(creator.project.tabs(for: workspace).first)
        let agent = try #require(tab.agentPane)
        #expect(await eventually { agent.command != nil })
        // Up, its prompt not submitted yet: it still starts.
        creator.send(.sessionStart, to: agent)
        try await Task.sleep(for: .milliseconds(100))
        #expect(creator.pane.holdingWorkspaces == 1)
        // Gone idle without a turn.
        creator.send(.sessionEnd, to: agent)
        // The count that released the creator made the reports first.
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })
        #expect((await creator.harness.hooks.reports()).isEmpty)

        creator.send(.userPromptSubmit, source: "user", to: agent)
        #expect(await eventually { creator.pane.holdingWorkspaces == 1 })
        creator.project.tabState.removeTab(tab)
        #expect(await eventually { (await creator.harness.hooks.reports()).count == 1 })
        let entry = try #require((await creator.harness.hooks.reports()).values.first)
        #expect(entry.report.outcome == .error)
        #expect(entry.report.text == WorkspaceWork.stoppedNote)
    }

    @Test("A child whose setup fails as it is created reports the end of the setup's output")
    func setupFailure() async throws {
        let creator = try await creator()
        creator.harness.worktrees.createSetup.withLock {
            $0 = .finished(ProcessResult(status: 2, stdout: Data(), stderr: Data("npm ERR! missing\n".utf8)))
        }
        let result = await AgentWorkspaceBroker(app: creator.store).call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": "Build the form", "name": "form", "type": "feature"]]],
            agentID: creator.pane.agentID
        )
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { (await creator.harness.hooks.reports()).count == 1 })
        let entry = try #require((await creator.harness.hooks.reports()).values.first)
        #expect(entry.report.outcome == .setupFailed)
        #expect(entry.report.text?.contains("npm ERR! missing") == true)
    }

    @Test("A child of several repositories waiting for Run this setup? holds its creator as preparing, with no report")
    func groupWaitsForApproval() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        try disk.write(".drakkar/workspace/workspace.json", #"{"setup": "true"}"#, in: disk.repo("ivroshe/api"))
        await disk.app.start(launchDirectory: nil)
        let root = await disk.open(disk.repo("ivroshe"))
        let creator = try #require(
            root.tabState.addTab(in: root.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        let result = await AgentWorkspaceBroker(app: disk.app).call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: [
                "tasks": [["task": "Build the form", "name": "form", "type": "feature", "projects": ["api", "web"]]]
            ],
            agentID: creator.agentID
        )
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { root.setups.groupApproval != nil })
        let model = try #require(root.workspaces.first { root.toolName(of: $0) == "form" })
        let played = disk.played
        #expect(await eventually { await played.counted().contains { $0.name == "form" } })
        let waiting = try #require(await played.counted().first { $0.name == "form" })
        #expect(waiting.isPreparing)
        #expect((await disk.played.reports()).isEmpty)

        let question = try #require(root.setups.groupApproval)
        #expect(question.workspace == model.path)
        await root.setups.approveGroupSetup(question)
        // Its agent is placed with its start; the window tells it ready once the host answered that start.
        #expect(
            await eventually {
                guard let child = await played.counted().first(where: { $0.name == "form" }) else { return false }
                return !child.agents.isEmpty && !child.isPreparing
            }
        )
        let started = try #require(await played.counted().first { $0.name == "form" })
        #expect(!started.isPreparing)
        #expect(!started.agents.isEmpty)
    }

    @Test("A child of several repositories whose project's setup fails reports setup_failed with that project's output")
    func groupSetupFailure() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        await disk.app.start(launchDirectory: nil)
        let root = await disk.open(disk.repo("ivroshe"))
        let api = try #require(root.members.first { $0.project.name == "api" })
        api.updatePreferences { entry in
            entry.setupCommand = "echo SQLSTATE unknown database >&2; exit 1"
            entry.workspaceSetupAnswered = true
        }
        let creator = try #require(
            root.tabState.addTab(in: root.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        let broker = AgentWorkspaceBroker(app: disk.app)
        let result = await broker.call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: [
                "tasks": [["task": "Build the form", "name": "form", "type": "feature", "projects": ["api", "web"]]]
            ],
            agentID: creator.agentID
        )
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { (await disk.played.reports()).count == 1 })
        let entry = try #require((await disk.played.reports()).values.first)
        #expect(entry.report.outcome == .setupFailed)
        #expect(entry.report.text?.contains("SQLSTATE unknown database") == true)
        let model = try #require(root.workspaces.first { root.toolName(of: $0) == "form" })
        #expect(root.setups.group(at: model.path)?.phase == .failed)
        #expect(root.creations.agentStage(of: model) == .setupFailed)
        // A repeated call answers with the workspace as it is now.
        let again = await broker.call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: [
                "tasks": [["task": "Build the form", "name": "form", "type": "feature", "projects": ["api", "web"]]]
            ],
            agentID: creator.agentID
        )
        #expect(again.text.contains("\"status\":\"setup_failed\""), "\(again.text)")
        let status = await broker.call(
            tool: DrakkarMCPTools.workspaceStatus,
            arguments: ["workspace": "form"],
            agentID: creator.agentID
        )
        #expect(status.text.contains("SQLSTATE unknown database"), "\(status.text)")
    }

    @Test("Closing a creator that waits only for its workspaces asks, names them, and keeps it on Keep running")
    func closeAsks() async throws {
        let creator = try await creator()
        let form = try await child(of: creator, name: "form")
        let search = try await child(of: creator, name: "search")
        creator.send(.stop)
        #expect(await eventually { creator.pane.holdingWorkspaces == 2 })
        #expect(await eventually { creator.pane.holdingNames.sorted() == [form.name, search.name].sorted() })
        #expect(creator.tab.isBusy)
        // Quit loses nothing of its own: the workspaces' agents count themselves.
        #expect(!creator.tab.closingInterrupts)

        creator.project.tabState.requestClose(creator.tab)
        guard case .close(let request) = creator.project.dialog else {
            Issue.record("expected the close dialog, got \(String(describing: creator.project.dialog))")
            return
        }
        #expect(request.tabIDs == [creator.tab.id])
        creator.project.tabState.answerClose(.keepRunning)
        #expect(creator.project.tabs.contains { $0 === creator.tab })
        #expect(!creator.project.openTabs.contains { $0 === creator.tab })
    }

    @Test("Reports whose answer never went out stay for the next Stop and the session's start")
    func answerNotSent() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.stop, message: "Form built.", to: child.pane)
        let answer = try #require(await wait.value)
        // On its way: no other request gets it meanwhile.
        #expect(
            await creator.harness.hooks.sessionStartContext(
                ofAgent: creator.pane.agentID,
                session: creator.session,
                reason: .resume
            ) == nil
        )

        answer.settle(false)
        #expect(
            await eventually { (await creator.harness.hooks.reports()).values.allSatisfy { $0.delivery == .pending } }
        )
        let context = await creator.harness.hooks.sessionStartContext(
            ofAgent: creator.pane.agentID,
            session: creator.session,
            reason: .resume
        )
        #expect(context == report("Workspace \(child.name) finished:\nForm built."))
    }

    @Test("Sent its last child's report, the creator waits until the wake makes it working, its answer still ringed")
    func waitsForWake() async throws {
        let creator = try await creator(turns: .harness(wakeGrace: .seconds(60)))
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.stop, message: "Form built.", to: child.pane)
        #expect(creator.sent(await wait.value) != nil)
        // The count that answered the wait kept the release from making it done.
        #expect(creator.pane.displayStatus == .waiting(agents: 0, workspaces: 1))
        #expect(creator.project.unseenEvent(of: creator.tab) == .done)

        await creator.wake()
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })
        #expect(creator.pane.displayStatus == .working)
        #expect(creator.project.unseenEvent(of: creator.tab) == .done)
    }

    @Test("A wake that does not come leaves the creator done with a ring after the grace; one never sent at once")
    func wakeNeverComes() async throws {
        let creator = try await creator(turns: .harness(wakeGrace: .milliseconds(50)))
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.stop, message: "Form built.", to: child.pane)
        #expect(creator.sent(await wait.value) != nil)
        #expect(await eventually { creator.pane.displayStatus == .done })
        #expect(creator.project.unseenEvent(of: creator.tab) == .done)

        // The next turn's report never reaches the hook: the creator is done at once.
        await creator.harness.hooks.engine.withLock({ $0 })?.setReportWakeGrace(.seconds(60))
        creator.send(.userPromptSubmit, source: "user")
        creator.send(.userPromptSubmit, source: "user", to: child.pane)
        #expect(await eventually { creator.pane.holdingWorkspaces == 1 })
        creator.send(.stop)
        let again = await creator.waitForReports()
        creator.send(.stop, message: "Form fixed.", to: child.pane)
        let answer = try #require(await again.value)
        answer.settle(false)
        #expect(await eventually { creator.pane.displayStatus == .done })
    }
}
