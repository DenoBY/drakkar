import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// What the window tells this Mac's host of the work of the workspaces its agents created: how far each is from its
/// agent's start; and the flows, whose Always rules the host gives its agents' sessions.
@MainActor
@Suite("Workspace work told to the host", .hangGuard)
struct WorkspaceWorkToldTests {
    /// A project whose workspaces' setup asks "Run this setup?" first.
    private func folderWithSetup() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-told-\(UUID().uuidString)", directoryHint: .isDirectory)
        let folder = root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"setup": "make up"}"#.utf8).write(to: folder.appending(path: "workspace.json"))
        return root
    }

    /// The setups told of the workspace at `folder`, in order; `nil` for "ready".
    private func setups(of folder: String, in log: HostCallLog) -> [ChildSetupState?] {
        log.sent.compactMap { call in
            guard call.method == RPCMethod.agentChildSetup.name,
                let params = try? call.params.decode(AgentChildSetupParams.self), params.workspace == folder
            else { return nil }
            return .some(params.setup)
        }
    }

    @Test("A child is told made ready while its setup waits and runs, and ready only after its agent's start went out")
    func readyAfterTheAgentsStart() async throws {
        let log = HostCallLog()
        let harness = Harness(root: try folderWithSetup(), transport: log.wrap)
        let project = await harness.open()
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        let results = await project.creations.newChildWorkspaces(
            parent: project.main,
            requests: [ChildWorkspaceRequest(task: "One", name: "one", type: "feature")]
        )
        guard case .success(let child) = try #require(results.first) else {
            Issue.record("Not created: \(results)")
            return
        }
        let folder = child.workspace.path.path(percentEncoded: false)
        #expect(await eventually { setups(of: folder, in: log) == [.preparing] })

        await project.setups.approveSetup(hash: try #require(project.setups.approval).hash)
        let tab = try #require(project.tabState.tab(for: child.workspace))
        #expect(await eventually { tab.agentPane?.command != nil })
        #expect(await eventually { setups(of: folder, in: log) == [.preparing, nil] })
        let calls = log.sent
        let start = calls.firstIndex { call in
            guard call.method == RPCMethod.agentStart.name,
                let params = try? call.params.decode(AgentStartParams.self)
            else { return false }
            return params.placement?.workspace?.folder == folder
        }
        let ready = calls.lastIndex { call in
            call.method == RPCMethod.agentChildSetup.name
                && (try? call.params.decode(AgentChildSetupParams.self))
                    == AgentChildSetupParams(
                        workspace: folder,
                        setup: nil
                    )
        }
        // Told ready before the host had its agent, the workspace would hold nobody for a moment: a false "stopped".
        #expect(try #require(start) < (try #require(ready)))
    }

    @Test("A child whose setup failed is told so with the end of its output")
    func setupFailed() async throws {
        let log = HostCallLog()
        let harness = Harness(root: try folderWithSetup(), transport: log.wrap)
        let project = await harness.open()
        harness.worktrees.createSetup.withLock {
            $0 = .finished(ProcessResult(status: 2, stdout: Data(), stderr: Data("make: *** [up] Error 2\n".utf8)))
        }
        let results = await project.creations.newChildWorkspaces(
            parent: project.main,
            requests: [ChildWorkspaceRequest(task: "One", name: "one", type: "feature")]
        )
        guard case .success(let child) = try #require(results.first) else {
            Issue.record("Not created: \(results)")
            return
        }
        let folder = child.workspace.path.path(percentEncoded: false)
        #expect(
            await eventually {
                guard case .failed(let output)? = setups(of: folder, in: log).last else { return false }
                return output.contains("make: *** [up] Error 2")
            }
        )
    }

    @Test("This Mac's host counts the workspace that holds an agent as the window does, from the fake repository")
    func hostCountsAsTheWindow() async throws {
        let harness = Harness()
        let project = await harness.open()
        let creator = try #require(project.tabState.newTab(.claude).agentPane)
        #expect(await eventually { creator.command != nil }, "The creator's agent never started")
        harness.store.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: creator.hookSession, agentID: creator.agentID)
        )
        harness.store.handle(
            ClaudeHookEvent(
                name: .userPromptSubmit,
                sessionID: creator.hookSession,
                agentID: creator.agentID,
                source: "user"
            )
        )
        let earlier = Set(project.workspaces.map(\.path))
        let result = await AgentWorkspaceBroker(app: harness.store).call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": "Build the form", "name": "form", "type": "feature"]]],
            agentID: creator.agentID
        )
        #expect(!result.isError, "\(result.text)")
        let workspace = try #require(project.workspaces.first { !earlier.contains($0.path) })
        let child = try #require(project.tabs(for: workspace).first?.agentPane)
        #expect(await eventually { child.command != nil }, "The child's agent never started")
        harness.store.handle(
            ClaudeHookEvent(
                name: .userPromptSubmit,
                sessionID: child.hookSession,
                agentID: child.agentID,
                source: "user"
            )
        )
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: creator.hookSession, agentID: creator.agentID))
        let engine = try #require(harness.hooks.engine.withLock { $0 })
        // The host first, then the window, which only takes the host's counts: a wait that runs out names its side.
        let hostHeld = await eventually { await engine.turn(ofAgent: creator.agentID)?.hold.workspaces == 1 }
        if !hostHeld { Issue.record("The host never counted the child: \(await holds(of: creator, in: engine))") }
        let windowHeld = await eventually { creator.holdingWorkspaces == 1 }
        if !windowHeld { Issue.record("The window never took the count: \(await holds(of: creator, in: engine))") }
        #expect(await engine.turn(ofAgent: creator.agentID)?.hold.names == creator.holdingNames)
        harness.store.handle(
            ClaudeHookEvent(
                name: .stop,
                sessionID: child.hookSession,
                agentID: child.agentID,
                lastAssistantMessage: "Built."
            )
        )
        let hostFree = await eventually { await engine.turn(ofAgent: creator.agentID)?.hold.workspaces == 0 }
        if !hostFree { Issue.record("The host never let the creator go: \(await holds(of: creator, in: engine))") }
        let windowFree = await eventually { creator.holdingWorkspaces == 0 }
        if !windowFree { Issue.record("The window never took the release: \(await holds(of: creator, in: engine))") }
        #expect(await engine.turn(ofAgent: creator.agentID)?.displayStatus == creator.displayStatus)
    }

    /// What holds the agent of `pane` on each side, for the message of a wait that ran out.
    private func holds(of pane: PaneModel, in engine: HostEngine) async -> String {
        let host = await engine.turn(ofAgent: pane.agentID)
        let hostHold = host.map { "\($0.hold.workspaces) \($0.hold.names), \($0.displayStatus)" } ?? "no turn"
        return "window \(pane.holdingWorkspaces) \(pane.holdingNames), \(pane.displayStatus); host \(hostHold)"
    }

    @Test("The flows, whose Always rules the agents' sessions start with, are told to the host")
    func flowRules() async throws {
        let log = HostCallLog()
        let harness = Harness(flowStore: FakeFlowStore(FlowsStoreTests.flows), transport: log.wrap)
        _ = await harness.open()
        #expect(await eventually { !rules(in: log).isEmpty })
    }

    /// The indices of the calls that tell the host the flows with a flow that has Always rules, in order.
    private func rules(in log: HostCallLog) -> [Int] {
        let sent = log.sent
        return sent.indices.filter { index in
            guard sent[index].method == RPCMethod.flowsSync.name,
                let copy = try? sent[index].params.decode(FlowsCopy.self)
            else { return false }
            return copy.flows.contains { copy.rulesContext(assigned: $0.slug, agent: .claude, limit: 10_000) != nil }
        }
    }

    @Test("The Always rules of a project that opens reach the host before the start of its restored agent")
    func rulesBeforeRestoredAgentsStart() async throws {
        let harness = Harness(flowStore: FakeFlowStore(FlowsStoreTests.flows))
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(.claude).agentPane)
        #expect(await eventually { pane.command != nil })
        let state = harness.store.stateKeeper.snapshot()

        let log = HostCallLog()
        let again = Harness(flowStore: FakeFlowStore(FlowsStoreTests.flows), transport: log.wrap)
        again.appState.saved.withLock { value in
            var moved = state
            moved.windows[0].projects[0].root = again.root
            moved.windows[0].projects[0].workspaces[0].path = again.root
            value = moved
        }
        await again.store.start(launchDirectory: nil)
        let restored = try #require(again.store.appWindows.projects.first?.tabs.first?.agentPane)
        #expect(await eventually { restored.command != nil })
        let start = try #require(log.sent.firstIndex { $0.method == RPCMethod.agentStart.name })
        // Its session's start reads them: told after it, the session would start without them.
        let told = try #require(rules(in: log).first)
        #expect(told < start)
    }

    @Test("Rules the host did not take are told again without another change")
    func refusedRulesToldAgain() async throws {
        let log = HostCallLog()
        log.refuseNext(.flowsSync) { params in (try? params.decode(FlowsCopy.self))?.flows.isEmpty == false }
        let harness = Harness(flowStore: FakeFlowStore(FlowsStoreTests.flows), transport: log.wrap)
        let project = await harness.open()
        #expect(await eventually { rules(in: log).count == 2 })
        let pane = try #require(project.tabState.newTab(.shell).orderedPanes.first)
        let hooks = harness.hooks
        #expect(
            await eventually {
                await hooks.sessionStartContext(ofAgent: pane.agentID, session: "s", reason: nil)?
                    .contains(FlowRulesContext.toolsLine) == true
            }
        )
    }
}
