import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

private let clearedSession = "2b8d4f60-1a3c-4e5f-8a7b-9c0d1e2f3a4b"
private let nextSession = "3c9e5a71-2b4d-4f6a-9b8c-0d1e2f3a4b5c"

/// An agent whose turn ends while the workspaces it created with `create_workspaces` still work:
/// `waiting · N workspaces`, then done, or an error when one of them failed, with a ring and no notice of
/// its own.
@MainActor
@Suite("Waiting for workspaces")
struct WorkspaceWaitTests {
    /// A claude tab on the main checkout behind a shell tab, with Drakkar in the background: every notice
    /// is posted.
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
            error: String? = nil,
            to pane: PaneModel? = nil
        ) {
            let agentID = (pane ?? self.pane).agentID
            store.handle(
                ClaudeHookEvent(
                    name: name,
                    sessionID: session ?? (pane ?? self.pane).hookSession,
                    agentID: agentID,
                    error: error,
                    source: source,
                    reason: reason
                )
            )
        }

        /// Has the agents' session registry list the process `pid` of the agent in `pane`, and waits until the pane
        /// has it.
        func listProcess(_ pid: Int32, of pane: PaneModel) async -> Bool {
            guard await harness.list([AgentPresence(pid: pid, sessionID: pane.hookSession)]) else { return false }
            return await eventually { pane.processID == pid }
        }

        /// The tabs of the notifications posted so far.
        var notified: [String] {
            harness.notifier.posted.withLock { $0.filter { $0.kind != .workspacesCreated }.compactMap(\.tabID) }
        }

        /// The kinds of the notifications of the creator's own status posted so far.
        var notifiedOwn: [AgentStateNotice.Kind] {
            harness.notifier.posted.withLock { posted in
                posted.filter { $0.kind != .workspacesCreated && $0.tabID == tab.id.uuidString }.compactMap(\.kind)
            }
        }

        func sendSubagent(_ name: ClaudeHookEvent.Name, _ id: String) {
            store.handle(
                ClaudeHookEvent(name: name, sessionID: pane.hookSession, agentID: pane.agentID, subagentID: id)
            )
        }
    }

    private func creator(turns: AgentTurnTimings = .harness()) async throws -> Creator {
        let harness = Harness(turns: turns)
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        let session = try #require(pane.sessionID)
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
        project.tabState.newTab(.shell)
        harness.store.appWindows.isActive = false
        let creator = Creator(harness: harness, project: project, tab: tab, pane: pane, session: session)
        creator.send(.userPromptSubmit, source: "user")
        return creator
    }

    /// Has the creator's agent, or `agent`, make child `form` with `create_workspaces` and returns its
    /// agent's pane, working on the task.
    private func child(of creator: Creator, name: String = "form", by agent: PaneModel? = nil) async throws
        -> PaneModel
    {
        let earlier = Set(creator.project.workspaces.map(\.path))
        let result = await AgentWorkspaceBroker(app: creator.store).call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": .string("Build the \(name)"), "name": .string(name), "type": "feature"]]],
            agentID: (agent ?? creator.pane).agentID
        )
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { creator.project.creations.pending.isEmpty })
        let workspace = try #require(creator.project.workspaces.first { !earlier.contains($0.path) })
        let pane = try #require(creator.project.tabs(for: workspace).first?.agentPane)
        #expect(await eventually { pane.command != nil })
        creator.send(.userPromptSubmit, source: "user", to: pane)
        return pane
    }

    @Test(
        "The creator's answer while its child works is Finished, and it waits; the child's end makes it done with a ring only"
    )
    func waitsForChild() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        #expect(await eventually { creator.pane.holdingWorkspaces == 1 })
        #expect(creator.pane.statusWord == "working")

        creator.send(.stop)
        #expect(creator.pane.displayStatus == .waiting(agents: 0, workspaces: 1))
        #expect(creator.pane.statusWord == "waiting · 1 workspace")
        #expect(creator.project.unseenEvent(of: creator.tab) == .done)
        #expect(await eventually { creator.notifiedOwn == [.finished] })
        // Quit stops nothing of its own: its child works in a tab of its own. Closing its tab asks, as the
        // child's report would miss it.
        #expect(!creator.tab.closingInterrupts)
        #expect(creator.tab.isBusy)
        #expect(!creator.store.busyPlaces.contains { $0.name == creator.project.mainName })

        creator.send(.stop, to: child)
        #expect(child.displayStatus == .done)
        #expect(await eventually { creator.pane.displayStatus == .done })
        #expect(creator.project.unseenEvent(of: creator.tab) == .done)
        let childTab = try #require(creator.project.tabs.first { $0.panes[child.id] != nil })
        #expect(await eventually { creator.notified == [creator.tab.id.uuidString, childTab.id.uuidString] })
        try await Task.sleep(for: .milliseconds(100))
        #expect(creator.notified == [creator.tab.id.uuidString, childTab.id.uuidString])
    }

    @Test(
        "A child whose claude ends in error makes its waiting creator an error, with a ring only, until its next prompt"
    )
    func childErrorMakesCreatorError() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 workspace" })
        #expect(await eventually { creator.notifiedOwn == [.finished] })

        creator.send(.stopFailure, error: "server_error", to: child)
        #expect(child.displayStatus == .error)
        #expect(await eventually { creator.pane.displayStatus == .error })
        #expect(creator.pane.statusWord == "error")
        #expect(creator.pane.activity == nil)
        #expect(creator.project.unseenEvent(of: creator.tab) == .error)
        let childTab = try #require(creator.project.tabs.first { $0.panes[child.id] != nil })
        #expect(await eventually { creator.notified == [creator.tab.id.uuidString, childTab.id.uuidString] })
        try await Task.sleep(for: .milliseconds(100))
        #expect(creator.notified == [creator.tab.id.uuidString, childTab.id.uuidString])

        creator.send(.userPromptSubmit, source: "user")
        #expect(creator.pane.displayStatus == .working)
        #expect(creator.project.unseenEvent(of: creator.tab) == nil)
    }

    /// Has the agent in `pane` run into the usage limit, used up until `resetsAt`.
    private func limit(_ creator: Creator, resetsAt: Date, to pane: PaneModel) {
        let usage = AgentUsage(fiveHour: AgentUsage.Limit(percent: 100, resetsAt: resetsAt))
        creator.store.playUsage(usage, ofAgent: pane.agentID)
        creator.send(.stopFailure, error: "rate_limit", to: pane)
    }

    @Test("A child at the usage limit lets its waiting creator go at that limit: a grey ring, no notice of its own")
    func childLimitMakesCreatorLimit() async throws {
        let creator = try await creator(turns: .harness(checkInterval: .milliseconds(20)))
        let clock = creator.harness.clock.stop()
        let child = try await child(of: creator)
        creator.send(.stop)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 workspace" })
        #expect(await eventually { creator.notifiedOwn == [.finished] })

        let reset = clock.date.addingTimeInterval(3600)
        limit(creator, resetsAt: reset, to: child)
        #expect(child.displayStatus == .limit(resetsAt: reset))
        #expect(await eventually { creator.pane.displayStatus == .limit(resetsAt: reset) })
        #expect(creator.project.unseenEvent(of: creator.tab) == .limit(resetsAt: nil))
        let childTab = try #require(creator.project.tabs.first { $0.panes[child.id] != nil })
        #expect(await eventually { creator.notified == [creator.tab.id.uuidString, childTab.id.uuidString] })
        #expect(creator.notifiedOwn == [.finished])

        // Both go idle as the limit starts over, with no notice.
        clock.date = reset
        #expect(await eventually { creator.pane.displayStatus == .idle && child.displayStatus == .idle })
        try await Task.sleep(for: .milliseconds(60))
        #expect(creator.notified == [creator.tab.id.uuidString, childTab.id.uuidString])
    }

    @Test(
        "A creator still working when its child hits the usage limit is at that limit on its Stop, its answer Finished"
    )
    func childLimitWhileCreatorWorks() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        let reset = Date().addingTimeInterval(3600)
        limit(creator, resetsAt: reset, to: child)
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })
        #expect(creator.pane.displayStatus == .working)

        creator.send(.stop)
        #expect(creator.pane.displayStatus == .limit(resetsAt: reset))
        #expect(creator.project.unseenEvent(of: creator.tab) == .limit(resetsAt: nil))
        #expect(await eventually { creator.notifiedOwn == [.finished] })
        // The user's next prompt and turn forget it.
        creator.send(.userPromptSubmit, source: "user")
        creator.send(.stop)
        #expect(creator.pane.displayStatus == .done)
    }

    @Test("The answer to the user's prompt while a child held its creator is Finished, though that child hit the limit")
    func childLimitAfterUsersPrompt() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 workspace" })
        #expect(await eventually { creator.notifiedOwn == [.finished] })
        creator.send(.userPromptSubmit, source: "user")
        limit(creator, resetsAt: Date().addingTimeInterval(3600), to: child)
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })
        creator.send(.stop)
        #expect(creator.pane.displayStatus.isLimit)
        #expect(await eventually { creator.notifiedOwn == [.finished, .finished] })
    }

    @Test("Of two children one at the usage limit and one in error: the creator's release is an error")
    func childErrorOverLimit() async throws {
        let creator = try await creator()
        let form = try await child(of: creator, name: "form")
        let part = try await child(of: creator, name: "part")
        creator.send(.stop)
        #expect(await eventually { creator.pane.statusWord == "waiting · 2 workspaces" })
        limit(creator, resetsAt: Date().addingTimeInterval(3600), to: form)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 workspace" })
        creator.send(.stopFailure, error: "server_error", to: part)
        #expect(await eventually { creator.pane.displayStatus == .error })
    }

    @Test("Of two children one done and one in error: the creator's release is an error; both done, it is done")
    func oneChildErrorAmongTwo() async throws {
        let creator = try await creator()
        let form = try await child(of: creator, name: "form")
        let search = try await child(of: creator, name: "search")
        creator.send(.stop)
        #expect(await eventually { creator.pane.statusWord == "waiting · 2 workspaces" })
        creator.send(.stopFailure, error: "server_error", to: form)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 workspace" })
        creator.send(.stop, to: search)
        #expect(await eventually { creator.pane.displayStatus == .error })
        #expect(creator.project.unseenEvent(of: creator.tab) == .error)

        // The next turn's children both end well.
        creator.send(.userPromptSubmit, source: "user")
        creator.send(.userPromptSubmit, source: "user", to: form)
        creator.send(.userPromptSubmit, source: "user", to: search)
        creator.send(.stop)
        #expect(await eventually { creator.pane.statusWord == "waiting · 2 workspaces" })
        creator.send(.stop, to: form)
        creator.send(.stop, to: search)
        #expect(await eventually { creator.pane.displayStatus == .done })
        #expect(creator.project.unseenEvent(of: creator.tab) == .done)
    }

    @Test("A child that ended in error before the wait does not make a later release an error")
    func earlierChildErrorIgnored() async throws {
        let creator = try await creator()
        let form = try await child(of: creator, name: "form")
        creator.send(.stopFailure, error: "server_error", to: form)
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })
        let search = try await child(of: creator, name: "search")
        creator.send(.stop)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 workspace" })
        creator.send(.stop, to: search)
        #expect(await eventually { creator.pane.displayStatus == .done })
        #expect(form.displayStatus == .error)
    }

    @Test("A child whose setup fails as it is created makes its waiting creator an error")
    func childSetupFailureMakesCreatorError() async throws {
        let creator = try await creator()
        creator.harness.worktrees.createSetup.withLock {
            $0 = .finished(ProcessResult(status: 2, stdout: Data(), stderr: Data("bad\n".utf8)))
        }
        // The creator's turn ends while the child's setup runs.
        creator.harness.worktrees.duringCreate.withLock {
            $0 = { @MainActor in
                creator.send(.stop)
                #expect(await eventually { creator.pane.statusWord == "waiting · 1 workspace" })
            }
        }
        let earlier = Set(creator.project.workspaces.map(\.path))
        let result = await AgentWorkspaceBroker(app: creator.store).call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": "Build the form", "name": "form", "type": "feature"]]],
            agentID: creator.pane.agentID
        )
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { creator.project.creations.pending.isEmpty })
        let workspace = try #require(creator.project.workspaces.first { !earlier.contains($0.path) })
        guard case .failed = creator.project.setups.status(at: workspace.path) else {
            Issue.record("expected a failed setup")
            return
        }
        #expect(await eventually { creator.pane.displayStatus == .error })
        #expect(creator.project.unseenEvent(of: creator.tab) == .error)
    }

    @Test("A grandchild in error makes its parent an error, and so the creator that waited for both")
    func grandchildErrorReachesCreator() async throws {
        let creator = try await creator()
        let form = try await child(of: creator, name: "form")
        let part = try await child(of: creator, name: "part", by: form)
        creator.send(.stop)
        creator.send(.stop, to: form)
        #expect(await eventually { form.statusWord == "waiting · 1 workspace" })
        #expect(creator.pane.statusWord == "waiting · 1 workspace")

        creator.send(.stopFailure, error: "overloaded", to: part)
        #expect(await eventually { form.displayStatus == .error })
        #expect(await eventually { creator.pane.displayStatus == .error })
    }

    @Test("A creator still waiting for its subagent when a failed child releases it ends its turn in error")
    func childErrorWhileSubagentRuns() async throws {
        let creator = try await creator(turns: .harness(wakeGrace: .milliseconds(50)))
        creator.sendSubagent(.subagentStart, "a1")
        let child = try await child(of: creator)
        creator.send(.stop)
        #expect(await eventually { creator.notifiedOwn == [.finished] })
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 agent · 1 workspace" })
        creator.send(.stopFailure, error: "server_error", to: child)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 agent" })

        creator.sendSubagent(.subagentStop, "a1")
        #expect(await eventually { creator.pane.displayStatus == .error })
        #expect(creator.project.unseenEvent(of: creator.tab) == .error)
        // The answer was told as it came; the end of the wait is a failure, not a second "Finished".
        #expect(await eventually { creator.notifiedOwn == [.finished, .failed] })
    }

    @Test("A creator woken by its subagent's result ends its next Stop in error after a failed child released it")
    func childErrorThenWokenStop() async throws {
        let creator = try await creator()
        creator.sendSubagent(.subagentStart, "a1")
        let child = try await child(of: creator)
        creator.send(.stop)
        #expect(await eventually { creator.notifiedOwn == [.finished] })
        creator.send(.stopFailure, error: "server_error", to: child)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 agent" })
        creator.sendSubagent(.subagentStop, "a1")
        creator.send(.userPromptSubmit, source: "system")
        #expect(creator.pane.displayStatus == .working)
        creator.send(.stop)
        #expect(creator.pane.displayStatus == .error)
        #expect(await eventually { creator.notifiedOwn == [.finished, .failed] })
    }

    @Test("A creator still waiting for a shell when a failed child releases it is an error once the shell serves")
    func childErrorWhileShellRuns() async throws {
        let creator = try await creator(turns: .harness(probeInterval: .milliseconds(20)))
        let child = try await child(of: creator)
        #expect(await creator.listProcess(4242, of: creator.pane))
        creator.store.handle(
            ClaudeHookEvent(
                name: .stop,
                sessionID: creator.session,
                agentID: creator.pane.agentID,
                backgroundAgents: [],
                backgroundTasks: ["b1": .shell],
                backgroundCommands: ["b1": "npm run dev"]
            )
        )
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 shell · 1 workspace" })
        creator.send(.stopFailure, error: "server_error", to: child)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 shell" })

        creator.harness.serverProbe.serving.withLock { $0 = ["npm run dev"] }
        #expect(await eventually { creator.pane.displayStatus == .error })
        #expect(creator.project.unseenEvent(of: creator.tab) == .error)
    }

    @Test("The user's new prompt to a creator waiting for its subagent forgets the failed child that released it")
    func newPromptForgetsChildError() async throws {
        let creator = try await creator()
        creator.sendSubagent(.subagentStart, "a1")
        let child = try await child(of: creator)
        creator.send(.stop)
        creator.send(.stopFailure, error: "server_error", to: child)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 agent" })
        creator.send(.userPromptSubmit, source: "user")
        creator.send(.stop)
        #expect(creator.pane.displayStatus == .done)
    }

    @Test("Two children and background subagents count in one word; each child held until it is done")
    func countsBoth() async throws {
        let creator = try await creator()
        let form = try await child(of: creator, name: "form")
        _ = try await child(of: creator, name: "search")
        #expect(await eventually { creator.pane.holdingWorkspaces == 2 })
        creator.store.handle(
            ClaudeHookEvent(
                name: .subagentStart,
                sessionID: creator.session,
                agentID: creator.pane.agentID,
                subagentID: "a1"
            )
        )
        creator.send(.stop)
        #expect(creator.pane.statusWord == "waiting · 1 agent · 2 workspaces")
        creator.send(.stop, to: form)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 agent · 1 workspace" })
    }

    @Test("A workspace the user made, or one whose marker names no agent, holds nobody")
    func holdsNobody() async throws {
        let creator = try await creator()
        let made = await creator.project.creations.createWorkspace(
            NewWorkspaceRequest(
                branchName: "by-user",
                agent: .claude,
                requester: AgentRequester(pane: creator.pane.agentID, session: creator.session),
                startsWithTask: false
            )
        )
        let byUser = try made.get()
        let results = await creator.project.creations.newChildWorkspaces(
            parent: creator.project.main,
            requests: [ChildWorkspaceRequest(task: "Old marker", name: "old-marker", type: "feature")]
        )
        let old = try #require(try results.first?.get())
        #expect(await eventually { creator.project.creations.pending.isEmpty })
        for workspace in [byUser, old.workspace] {
            let pane = try #require(creator.project.tabs(for: workspace).first?.agentPane)
            #expect(await eventually { pane.command != nil })
            creator.send(.userPromptSubmit, source: "user", to: pane)
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(creator.pane.holdingWorkspaces == 0)
        creator.send(.stop)
        #expect(creator.pane.displayStatus == .done)
    }

    @Test("After a relaunch the resumed session's pane, with a new id, waits for the child its session created")
    func matchesSession() async throws {
        let creator = try await creator()
        _ = try await child(of: creator)
        creator.project.tabState.removeTab(creator.tab)
        let resumed = try #require(creator.project.tabState.newTab(.claude).agentPane)
        #expect(resumed.agentID != creator.pane.agentID)
        // Its claude starts before it reports the session it resumed.
        #expect(await eventually { resumed.command != nil })
        creator.send(.sessionStart, session: creator.session, source: "resume", to: resumed)
        creator.send(.userPromptSubmit, source: "user", to: resumed)
        #expect(await eventually { resumed.holdingWorkspaces == 1 })
        creator.send(.stop, to: resumed)
        #expect(resumed.statusWord == "waiting · 1 workspace")
    }

    @Test("A child whose turn ends with only a server running holds its creator no longer once it is found")
    func childWithServer() async throws {
        let creator = try await creator(turns: .harness(probeInterval: .milliseconds(20)))
        let child = try await child(of: creator)
        creator.send(.stop)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 workspace" })

        #expect(await creator.listProcess(4242, of: child))
        creator.store.handle(
            ClaudeHookEvent(
                name: .stop,
                sessionID: child.hookSession,
                agentID: child.agentID,
                backgroundAgents: [],
                backgroundTasks: ["b1": .shell, "b2": .shell],
                backgroundCommands: ["b1": "npm run dev", "b2": "npm test"]
            )
        )
        #expect(child.statusWord == "waiting · 2 shells")
        creator.harness.serverProbe.serving.withLock { $0 = ["npm run dev"] }
        #expect(await eventually { child.statusWord == "waiting · 1 shell" })
        #expect(creator.pane.statusWord == "waiting · 1 workspace")

        creator.store.handle(
            ClaudeHookEvent(
                name: .userPromptSubmit,
                sessionID: child.hookSession,
                agentID: child.agentID,
                prompt: "<task-notification> <task-id>b2</task-id> </task-notification>"
            )
        )
        creator.store.handle(
            ClaudeHookEvent(
                name: .stop,
                sessionID: child.hookSession,
                agentID: child.agentID,
                backgroundAgents: [],
                backgroundTasks: ["b1": .shell],
                backgroundCommands: ["b1": "npm run dev"]
            )
        )
        #expect(child.displayStatus == .done)
        #expect(await eventually { creator.pane.displayStatus == .done })
        #expect(creator.project.unseenEvent(of: creator.tab) == .done)
    }

    @Test("A done creator waits again while its child works again, then is done with a ring only")
    func waitsAgainForChild() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        #expect(await eventually { creator.notifiedOwn == [.finished] })
        creator.send(.stop, to: child)
        #expect(await eventually { creator.pane.displayStatus == .done })
        let childTab = try #require(creator.project.tabs.first { $0.panes[child.id] != nil })
        // The host tells the child's notice after the event: once the child works again, the host takes back one the
        // window has not shown yet, and it never shows.
        #expect(await eventually { creator.notified == [creator.tab.id.uuidString, childTab.id.uuidString] })
        creator.project.markSeen(creator.tab)
        #expect(creator.project.unseenEvent(of: creator.tab) == nil)

        creator.send(.userPromptSubmit, source: "user", to: child)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 workspace" })
        #expect(creator.project.unseenEvent(of: creator.tab) == nil)

        creator.send(.stop, to: child)
        #expect(await eventually { creator.pane.displayStatus == .done })
        #expect(creator.project.unseenEvent(of: creator.tab) == .done)
        #expect(await eventually { creator.notified.count == 3 })
        #expect(creator.notified == [creator.tab.id.uuidString, childTab.id.uuidString, childTab.id.uuidString])
    }

    @Test("A creator that wrote nothing since its tab was seen loses the ring of a release once it is held again")
    func falseDoneLosesRing() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        creator.project.markSeen(creator.tab)
        // The child is done for a moment, as when its background subagent hands back a result.
        creator.send(.stop, to: child)
        #expect(await eventually { creator.project.unseenEvent(of: creator.tab) == .done })

        creator.send(.userPromptSubmit, source: "system", to: child)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 workspace" })
        #expect(creator.project.unseenEvent(of: creator.tab) == nil)
        #expect(creator.tab.status == .waiting(agents: 0, workspaces: 1))
    }

    @Test("A creator that answered out of sight keeps its ring when held again, its dot waiting")
    func answerKeepsRing() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        creator.send(.stop, to: child)
        #expect(await eventually { creator.project.unseenEvent(of: creator.tab) == .done })

        creator.send(.userPromptSubmit, source: "user", to: child)
        #expect(await eventually { creator.pane.statusWord == "waiting · 1 workspace" })
        #expect(creator.project.unseenEvent(of: creator.tab) == .done)
        #expect(creator.tab.status == .waiting(agents: 0, workspaces: 1))
    }

    @Test("A creator woken by its child's report ends that turn with a ring and no notice; a user prompt is told")
    func reportWakeNotNotified() async throws {
        let creator = try await creator(turns: .harness(wakeGrace: .seconds(60)))
        let child = try await child(of: creator)
        creator.send(.stop)
        #expect(await eventually { creator.notifiedOwn == [.finished] })
        let wait = Task { await creator.harness.hooks.waitForReports(ofAgent: creator.pane.agentID) }
        #expect(await eventually { creator.store.agentRuns.waitsForReports(creator.pane) })
        creator.send(.stop, to: child)
        let answer = try #require(await wait.value)
        answer.settle(true)
        // The wake comes once claude read the answer, after this Mac's host told the window it went out.
        #expect(await eventually { creator.pane.awaitedReportWake != nil })
        creator.send(.userPromptSubmit, source: "system")
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })
        creator.send(.stop)
        #expect(creator.pane.displayStatus == .done)
        #expect(creator.project.unseenEvent(of: creator.tab) == .done)
        let childTab = try #require(creator.project.tabs.first { $0.panes[child.id] != nil })
        #expect(await eventually { creator.notified == [creator.tab.id.uuidString, childTab.id.uuidString] })

        creator.send(.userPromptSubmit, source: "user")
        creator.send(.stop)
        #expect(await eventually { creator.notifiedOwn == [.finished, .finished] })
    }

    @Test("Children follow their creator's /clear: after a relaunch the pane that resumes the new session waits")
    func followsClear() async throws {
        let creator = try await creator()
        let form = try await child(of: creator)
        let workspace = try #require(
            creator.project.workspaces.first { creator.project.tabs(for: $0).contains { $0.panes[form.id] != nil } }
        )
        creator.send(.sessionEnd, reason: "clear")
        creator.send(.sessionStart, session: clearedSession, source: "clear")
        #expect(
            await eventually {
                creator.harness.worktrees.standIns.withLock { $0[workspace.path]?.session } == clearedSession
            }
        )

        // A relaunch: the pane has a new id, and its old one names nobody.
        let resumed = try await relaunch(creator, session: clearedSession)
        // Another /clear there: the marker's pane is gone, its session finds the agent.
        creator.send(.sessionStart, session: nextSession, source: "clear", to: resumed)
        #expect(
            await eventually {
                creator.harness.worktrees.standIns.withLock { $0[workspace.path]?.pane } == resumed.agentID
            }
        )
        #expect(creator.harness.worktrees.standIns.withLock { $0[workspace.path]?.session } == nextSession)

        let again = try await relaunch(creator, session: nextSession)
        creator.send(.userPromptSubmit, session: nextSession, source: "user", to: again)
        #expect(await eventually { again.holdingWorkspaces == 1 })
        creator.send(.stop, session: nextSession, to: again)
        #expect(again.statusWord == "waiting · 1 workspace")
    }

    @Test("Children follow their creator onto the fork its resume makes of a session that runs elsewhere")
    func followsFork() async throws {
        let creator = try await creator()
        let form = try await child(of: creator)
        let workspace = try #require(
            creator.project.workspaces.first { creator.project.tabs(for: $0).contains { $0.panes[form.id] != nil } }
        )
        // A relaunch with the session still open in a terminal: the resume forks it.
        creator.harness.sessions.live.withLock { $0 = [AgentPresence(pid: 99, sessionID: creator.session)] }
        creator.project.tabState.close(creator.tab, answer: .stop)
        creator.project.tabState.reopenClosedTab()
        let resumed = try #require(creator.project.activeTab?.agentPane)
        #expect(await eventually { resumed.command?.command?.contains("--fork-session") == true })
        let fork = try #require(resumed.sessionID)
        #expect(fork != creator.session)
        #expect(
            await eventually {
                creator.harness.worktrees.standIns.withLock { $0[workspace.path]?.session } == fork
            }
        )
        #expect(creator.harness.worktrees.standIns.withLock { $0[workspace.path]?.pane } == resumed.agentID)

        let again = try await relaunch(creator, session: fork)
        creator.send(.userPromptSubmit, session: fork, source: "user", to: again)
        #expect(await eventually { again.holdingWorkspaces == 1 })
        creator.send(.stop, session: fork, to: again)
        #expect(again.statusWord == "waiting · 1 workspace")
    }

    @Test("A child whose creator clears while it is being created names the creator's new session")
    func followsClearDuringCreation() async throws {
        let creator = try await creator()
        creator.harness.worktrees.duringCreate.withLock {
            $0 = { @MainActor in
                creator.send(.sessionEnd, reason: "clear")
                creator.send(.sessionStart, session: clearedSession, source: "clear")
            }
        }
        let form = try await child(of: creator)
        let workspace = try #require(
            creator.project.workspaces.first { creator.project.tabs(for: $0).contains { $0.panes[form.id] != nil } }
        )
        #expect(
            await eventually {
                creator.harness.worktrees.standIns.withLock { $0[workspace.path]?.session } == clearedSession
            }
        )
        let standIn = AgentSeat(pane: creator.pane.agentID, session: clearedSession)
        #expect(
            workspace.record.requester
                == AgentRequester(pane: creator.pane.agentID, session: creator.session, standIn: standIn)
        )

        let resumed = try await relaunch(creator, session: clearedSession)
        creator.send(.userPromptSubmit, session: clearedSession, source: "user", to: resumed)
        #expect(await eventually { resumed.holdingWorkspaces == 1 })
    }

    /// Closes the creator's tab and opens a claude tab that resumes `session`, as a relaunch does.
    private func relaunch(_ creator: Creator, session: String) async throws -> PaneModel {
        let tab = try #require(creator.project.tabs.first { $0.agentPane?.sessionID == session })
        creator.project.tabState.removeTab(tab)
        let resumed = try #require(creator.project.tabState.newTab(.claude).agentPane)
        #expect(await eventually { resumed.command != nil })
        creator.send(.sessionStart, session: session, source: "resume", to: resumed)
        return resumed
    }

    @Test("create_workspaces writes the caller's pane and session into the child's request")
    func requesterInOptions() async throws {
        let creator = try await creator()
        _ = try await child(of: creator)
        let options = try #require(creator.harness.worktrees.createdOptions.withLock { $0.last })
        #expect(options.paneID == creator.pane.agentID)
        #expect(options.sessionID == creator.session)
        #expect(options.createdBy == .agent)
    }
}
