#if DEBUG
    import DrakkarHost
    import DrakkarModel
    import DrakkarProtocol
    import DrakkarTestSupport
    import Foundation
    import Testing

    @testable import DrakkarState

    @MainActor
    @Suite("An agent that tells its session only once it runs", .hangGuard)
    struct LateSessionTests {
        private let agent = AgentUnderTest.fake
        private let first = "11111111-1111-4111-8111-111111111111"
        private let second = "22222222-2222-4222-8222-222222222222"

        private func hook(_ moment: AgentUnderTest.Moment, of session: String, in pane: PaneModel, _ harness: Harness)
            async
        {
            let body = Data(agent.hook(moment, session: session))
            _ = await harness.hooks.receiveHook(body, of: agent.kind, agentID: pane.agentID)
        }

        private func startedPane(in project: ProjectStore) async throws -> PaneModel {
            let pane = try #require(project.tabState.newTab(agent.kind).agentPane)
            #expect(await eventually { pane.command != nil })
            #expect(pane.sessionID == nil)
            return pane
        }

        @Test("Its first hook ties the pane to it; Restart forgets it, and a late hook of the last run does not return")
        func firstHookTies() async throws {
            let harness = Harness(agent: agent)
            let project = await harness.open()
            let pane = try await startedPane(in: project)
            await hook(.sessionStarted, of: first, in: pane, harness)
            #expect(await eventually { pane.sessionID == first })

            let generation = pane.generation
            project.panePrograms.launch(pane, start: .new())
            #expect(await eventually { pane.generation > generation })
            #expect(pane.sessionID == nil)
            await hook(.turnEnded("Late."), of: first, in: pane, harness)
            await hook(.sessionStarted, of: second, in: pane, harness)
            #expect(await eventually { pane.sessionID == second })
            #expect(pane.status != .done)
        }

        @Test("A fork that did not start and is tried again still goes on with the session it left")
        func forkTriedAgain() {
            let pane = PaneModel(kind: agent.kind, directory: URL(filePath: "/p", directoryHint: .isDirectory))
            pane.launch.awaitedSession = .goingOn(from: first)
            pane.begin(.fork(sessionID: first))
            #expect(pane.launch.awaitedSession == .goingOn(from: first))
            pane.begin(.new())
            #expect(pane.launch.awaitedSession == .new)
        }

        @Test("What the host last knew of the agent names its session when the window missed its first event")
        func recordNamesTheSession() async throws {
            let harness = Harness(agent: agent)
            let project = await harness.open()
            let pane = try await startedPane(in: project)
            harness.store.agentRuns.adoptAgentRecords([
                AgentRecord(agentID: pane.agentID, sessionID: first, status: .working, usage: nil, at: Date())
            ])
            #expect(pane.sessionID == first)
            #expect(pane.status == .working)
        }

        @Test("A workspace opens its last agent anew rather than on the other agent's conversation")
        func otherAgentsSession() async throws {
            let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]), agent: agent)
            let project = await harness.open()
            let workspace = try #require(project.workspaces.first)
            workspace.lastRan = .claude
            workspace.lastSession = AgentSession(agent: agent.kind, id: first)
            project.tabState.open(workspace)
            let pane = try #require(project.tabState.tab(for: workspace)?.agentPane)
            #expect(await eventually { pane.command != nil })
            #expect(pane.kind == .claude)
            #expect(pane.sessionID != nil && pane.sessionID != first)
        }

        @Test("A task taken before the session is known names it once it is")
        func backlogLinkFollows() async throws {
            let harness = Harness(agent: agent)
            let project = await harness.open()
            let pane = try await startedPane(in: project)
            let backlog = try #require(project.rootBacklog)
            await backlog.load()
            try backlog.add(title: "Split the parser", body: "", label: .bug)
            try backlog.take(1, link: project.backlogLink(of: pane))
            await hook(.sessionStarted, of: first, in: pane, harness)
            #expect(
                await eventually { backlog.task(1)?.link == .mainSession(paneID: pane.id, sessionID: first) }
            )
        }

        @Test("Its workspaces follow it onto the fork of a session that runs elsewhere, once the fork tells its own")
        func childrenFollowTheFork() async throws {
            let harness = Harness(agent: agent)
            let project = await harness.open()
            let creator = try await startedPane(in: project)
            await hook(.sessionStarted, of: first, in: creator, harness)
            await hook(.prompt("split it"), of: first, in: creator, harness)
            #expect(await eventually { creator.sessionID == first && creator.hasTranscript })
            let made = await AgentWorkspaceBroker(app: harness.store).call(
                tool: DrakkarMCPTools.createWorkspaces,
                arguments: ["tasks": [["task": "Build the form", "name": "form", "type": "feature"]]],
                agentID: creator.agentID
            )
            #expect(!made.isError, "\(made.text)")
            #expect(await eventually { project.creations.pending.isEmpty })
            let child = try #require(project.workspaces.first { $0.record.createdBy == .agent })
            #expect(child.record.requester == AgentRequester(pane: creator.agentID, session: first))

            harness.sessions.live.withLock { $0 = [AgentPresence(pid: 99, sessionID: first)] }
            let tab = try #require(project.tabs.first { $0.panes[creator.id] != nil })
            project.tabState.close(tab, answer: .stop)
            project.tabState.reopenClosedTab()
            let resumed = try #require(project.activeTab?.agentPane)
            #expect(await eventually { resumed.command?.command?.contains("--copy") == true })
            #expect(resumed.sessionID == nil)
            #expect(child.record.requester.standIn == nil)

            await hook(.sessionStarted, of: second, in: resumed, harness)
            let standIn = AgentSeat(pane: resumed.agentID, session: second)
            #expect(await eventually { child.record.requester.standIn == standIn })
            #expect(await eventually { harness.worktrees.standIns.withLock { $0[child.path] } == standIn })
        }
    }
#endif
