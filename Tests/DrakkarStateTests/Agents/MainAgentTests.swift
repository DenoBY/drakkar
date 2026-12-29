#if DEBUG
    import DrakkarCore
    import DrakkarModel
    import DrakkarServices
    import DrakkarTestSupport
    import Foundation
    import Testing

    @testable import DrakkarState

    @MainActor
    @Suite("The main agent starts wherever nothing names another", .hangGuard)
    struct MainAgentTests {
        private static let notes = URL(filePath: "/notes", directoryHint: .isDirectory)

        private func harness(
            workspaces: [String] = [],
            scratch: ScratchState? = nil,
            chosen: AgentKind? = .fake
        ) -> Harness {
            let harness = Harness(repository: FakeRepository(workspaces: workspaces), agent: .fake)
            harness.settings.current.withLock { $0.chosenMainAgent = chosen }
            if let scratch { harness.appState.saved.withLock { $0 = AppState(scratch: scratch) } }
            harness.files.add(Self.notes, .folder)
            return harness
        }

        @Test("Without a choice it is Claude")
        func unchosen() async {
            let harness = harness(chosen: nil)
            let project = await harness.open()
            #expect(project.mainAgent == .claude)
        }

        @Test("Setup help and an agent started again in a shell take it")
        func tabs() async throws {
            let harness = harness()
            let project = await harness.open()
            #expect(project.tabState.startSetupAssistant(prompt: "Set up").kind == .fake)

            let shell = try #require(project.tabState.newTab(.shell).orderedPanes.first)
            project.panePrograms.restart(shell)
            #expect(shell.kind == .fake)
        }

        @Test("A workspace nothing ran in opens with it; one an agent ran in keeps its own")
        func workspaces() async throws {
            let harness = harness(workspaces: ["ws-1", "ws-2"])
            let project = await harness.open()
            let fresh = try #require(project.workspaces.first)
            let used = try #require(project.workspaces.last)
            used.lastRan = .claude
            #expect(project.agent(of: fresh) == .fake)
            #expect(project.agent(of: used) == .claude)

            project.tabState.open(fresh)
            project.tabState.open(used)
            #expect(project.tabState.tab(for: fresh)?.agentPane?.kind == .fake)
            #expect(project.tabState.tab(for: used)?.agentPane?.kind == .claude)
        }

        @Test("New workspace offers it first, and Try again keeps the agent of the request")
        func newWorkspaceForm() async {
            let harness = harness()
            let project = await harness.open()
            #expect(NewWorkspaceForm(project: project, suggestedName: "ws-1", refs: []).agent == .fake)
            let again = NewWorkspaceForm(
                project: project,
                suggestedName: "ws-1",
                refs: [],
                filledWith: NewWorkspaceRequest(agent: .claude)
            )
            #expect(again.agent == .claude)
        }

        @Test("A point of an Inbox report and a Backlog task start it, in the main checkout and in a workspace")
        func inbox() async throws {
            let harness = harness()
            let project = await harness.open()
            _ = project.startInMainCheckout(title: "Fix the 500", prompt: "Fix it")
            #expect(project.mainTabs.last?.agentPane?.kind == .fake)

            let made = await project.startTaskWorkspace(
                TaskWorkspace(title: "Fix the 404", prompt: "Fix it"),
                isUsersOwn: true
            )
            guard case .success = made else {
                Issue.record("No workspace was made: \(made)")
                return
            }
            let workspace = try #require(project.workspaces.first)
            #expect(await eventually { project.tabState.tab(for: workspace)?.agentPane?.kind == .fake })
        }

        @Test("A new conversation of Ask is its own")
        func ask() async throws {
            let harness = harness()
            let project = await harness.open()
            await project.ask.restored()
            #expect(project.ask.send("Why?", in: project.main.path))
            #expect(project.ask.openConversation(of: project.main.path)?.agent == .fake)
        }

        @Test("A new Scratch tab starts it; a session kept without its agent goes on with Claude")
        func scratch() async throws {
            let tab = ScratchTabRecord(id: UUID(), kind: .agent, session: "s-old")
            let old = Data(#"{"id": "s-old", "folder": "file:///notes/"}"#.utf8)
            let session = try JSONDecoder().decode(ScratchSessionRecord.self, from: old)
            let harness = harness(scratch: ScratchState(tabs: [tab], activeTab: tab.id, sessions: [session]))
            _ = await harness.open()
            let scratch = harness.store.scratch
            #expect(scratch.tabs.first?.agent == .claude)

            let added = scratch.newTab(.agent, on: nil)
            #expect(added.agent == .fake)
            #expect(await eventually { added.pane?.kind == .fake })
        }

        @Test("A Scratch tab picked for another agent starts it in its own mode, and keeps it over a relaunch")
        func scratchPick() async throws {
            let harness = harness(chosen: .claude)
            harness.settings.current.withLock {
                $0.scratch[permissionModeOf: .claude] = ClaudePermissionMode.plan.id
                $0.scratch[permissionModeOf: .fake] = FakeAgent.free
            }
            _ = await harness.open()
            let scratch = harness.store.scratch
            let tab = scratch.newTab(running: .fake, on: nil)
            #expect(await eventually { tab.pane?.kind == .fake })
            #expect(tab.saved.agent == .fake)

            let restored = ScratchTab(restoring: tab.saved, store: scratch)
            #expect(restored.agent == .fake)
            #expect(scratch.newTab(running: .shell, on: nil).saved.agent == nil)
        }

        @Test("A Scratch tab keeps its agent for its next session after the main one changed")
        func scratchKeepsAgent() async throws {
            let harness = harness(chosen: .claude)
            _ = await harness.open()
            let tab = harness.store.scratch.newTab(.agent, on: nil)
            #expect(await eventually { tab.pane?.kind == .claude })
            let first = tab.pane

            var settings = harness.store.settings
            settings.chosenMainAgent = .fake
            await harness.store.appSettings.save(settings)
            tab.begin(.newSession)
            #expect(await eventually { tab.pane != nil && tab.pane !== first })
            #expect(tab.pane?.kind == .claude)
        }

        @Test("A workspace of an earlier launch goes on with the session it has, whichever agent is the main one")
        func earlierSession() async throws {
            let harness = harness(workspaces: ["ws-1"])
            let project = await harness.open()
            let workspace = try #require(project.workspaces.first)
            let session = SessionSummary(
                id: "11111111-1111-4111-8111-111111111111",
                agent: .claude,
                cwd: workspace.path,
                title: "Fix it",
                titleSource: .firstPrompt,
                branch: "ws-1",
                messageCount: 2,
                startedAt: nil,
                updatedAt: .now,
                isHeadless: false,
                transcript: URL(filePath: "/t/1.jsonl")
            )
            harness.sessions.summaries.withLock { $0 = [session] }
            project.tabState.open(workspace)
            let pane = try #require(project.tabState.tab(for: workspace)?.orderedPanes.first)
            #expect(await eventually { pane.command != nil })
            #expect(pane.kind == .claude)
        }
    }
#endif
