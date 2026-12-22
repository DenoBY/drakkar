import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Tab titles")
struct TabTitleTests {
    private struct Setup {
        let harness: Harness
        let project: ProjectStore
    }

    private func opened(workspaces: [String] = []) async -> Setup {
        let harness = Harness(repository: FakeRepository(workspaces: workspaces))
        let project = await harness.open()
        harness.store.appWindows.isActive = false
        return Setup(harness: harness, project: project)
    }

    private func claudeTab(in project: ProjectStore) async throws -> (TabModel, PaneModel) {
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        return (tab, pane)
    }

    private func hook(
        _ name: ClaudeHookEvent.Name,
        _ pane: PaneModel,
        session: String? = nil,
        prompt: String? = nil,
        title: String? = nil,
        source: String? = nil
    ) -> ClaudeHookEvent {
        ClaudeHookEvent(
            name: name,
            sessionID: session ?? pane.sessionID ?? "s1",
            agentID: pane.agentID,
            source: source,
            sessionTitle: title,
            prompt: prompt
        )
    }

    // MARK: - Order

    @Test("An agent's tab goes by its session: the rename, the title the agent gave it, the first prompt")
    func agentOrder() async throws {
        let setup = await opened()
        let (project, store) = (setup.project, setup.harness.store)
        let (tab, pane) = try await claudeTab(in: project)
        #expect(project.tabState.title(of: tab) == "New session")

        store.handle(hook(.sessionStart, pane, source: "startup"))
        store.handle(hook(.userPromptSubmit, pane, prompt: "@src/index.ts Add ring buffer\n  for scrollback lines"))
        #expect(project.tabState.title(of: tab) == "Add ring buffer for scrollback lines")
        store.handle(hook(.userPromptSubmit, pane, prompt: "And tests"))
        #expect(project.tabState.title(of: tab) == "Add ring buffer for scrollback lines")

        let session = try #require(pane.sessionID)
        setup.harness.sessions.titles.withLock { $0[session] = SessionTitle(text: "Ring buffer", source: .generated) }
        store.handle(hook(.stop, pane))
        #expect(await eventually { project.tabState.title(of: tab) == "Ring buffer" })

        store.handle(hook(.userPromptSubmit, pane, prompt: "More", title: "tests"))
        #expect(project.tabState.title(of: tab) == "tests")

        project.tabState.rename(tab, to: "  api docs ")
        #expect(project.tabState.title(of: tab) == "api docs")
        store.handle(hook(.userPromptSubmit, pane, prompt: "Again", title: "renamed again"))
        #expect(project.tabState.title(of: tab) == "api docs")
        project.tabState.rename(tab, to: "   ")
        #expect(tab.customTitle == nil)
        #expect(project.tabState.title(of: tab) == "renamed again")
    }

    @Test("A prompt of nothing but files and pastes names nothing; a wake is not the user's prompt")
    func promptWithoutWords() async throws {
        let setup = await opened()
        let (project, store) = (setup.project, setup.harness.store)
        let (tab, pane) = try await claudeTab(in: project)
        store.handle(hook(.sessionStart, pane, source: "startup"))
        store.handle(hook(.userPromptSubmit, pane, prompt: "@README.md [Image #1]"))
        #expect(project.tabState.title(of: tab) == "New session")
        store.handle(hook(.userPromptSubmit, pane, prompt: "[Pasted text #1 +20 lines] explain this"))
        #expect(project.tabState.title(of: tab) == "explain this")
    }

    @Test("A turn that ends before the agent titled its session takes the first prompt the transcript has")
    func transcriptFirstPrompt() async throws {
        let setup = await opened()
        let (project, store) = (setup.project, setup.harness.store)
        let (tab, pane) = try await claudeTab(in: project)
        let session = try #require(pane.sessionID)
        store.handle(hook(.sessionStart, pane, source: "resume"))
        setup.harness.sessions.titles.withLock { $0[session] = SessionTitle(text: "Fix login", source: .firstPrompt) }
        store.handle(hook(.stop, pane))
        #expect(await eventually { project.tabState.title(of: tab) == "Fix login" })
        #expect(pane.names.transcriptTitle == nil)
    }

    @Test("/clear starts a session of its own: the tab forgets the names of the one before")
    func clearForgets() async throws {
        let setup = await opened()
        let (project, store) = (setup.project, setup.harness.store)
        let (tab, pane) = try await claudeTab(in: project)
        store.handle(hook(.sessionStart, pane, source: "startup"))
        store.handle(hook(.userPromptSubmit, pane, prompt: "Fix login", title: "login"))
        #expect(project.tabState.title(of: tab) == "login")
        store.handle(
            ClaudeHookEvent(name: .sessionEnd, sessionID: pane.sessionID ?? "", agentID: pane.agentID, reason: "clear")
        )
        store.handle(hook(.sessionStart, pane, session: "s3", source: "clear"))
        #expect(project.tabState.title(of: tab) == "New session")
    }

    // MARK: - Numbers

    @Test("Two automatic titles of one copy that read the same are numbered; the user's names never are")
    func numbers() async throws {
        let setup = await opened()
        let project = setup.project
        let (first, _) = try await claudeTab(in: project)
        let (named, _) = try await claudeTab(in: project)
        let (second, _) = try await claudeTab(in: project)
        let (third, _) = try await claudeTab(in: project)
        project.tabState.rename(named, to: "New session")
        #expect(
            [first, named, second, third].map(project.tabState.title(of:))
                == ["New session", "New session", "New session 2", "New session 3"]
        )
        project.tabState.close(first, answer: .stop)
        #expect(
            [named, second, third].map(project.tabState.title(of:)) == ["New session", "New session", "New session 2"]
        )
    }

    // MARK: - Shells

    @Test("A shell is `shell`, its command's title while one runs, then `shell` again; two read `shell`, `shell 2`")
    func shells() async throws {
        let setup = await opened()
        let project = setup.project
        let tab = project.tabState.newTab(.shell)
        let other = project.tabState.newTab(.shell)
        let pane = try #require(tab.orderedPanes.first)
        #expect([tab, other].map(project.tabState.title(of:)) == ["shell", "shell 2"])

        pane.terminalTitle = "~/drakkar"
        #expect(project.tabState.title(of: tab) == "shell")
        pane.shell.promptShownAt = Date(timeIntervalSinceNow: -5)
        pane.terminalTitle = "npm run dev"
        #expect(project.tabState.title(of: tab) == "npm run dev")
        #expect(project.tabState.title(of: other) == "shell")
        pane.terminalTitle = "vite: localhost:5173"
        #expect(project.tabState.title(of: tab) == "npm run dev")

        project.panePrograms.commandFinished(in: pane, exitCode: 130, duration: .seconds(3))
        pane.terminalTitle = "~/drakkar/web"
        #expect([tab, other].map(project.tabState.title(of:)) == ["shell", "shell 2"])
    }

    // MARK: - Splits

    @Test("A tab of two agents goes by the one that had focus last; Send lists each by its own")
    func splitFollowsFocus() async throws {
        let setup = await opened()
        let (project, store) = (setup.project, setup.harness.store)
        let (tab, left) = try await claudeTab(in: project)
        let right = try #require(project.tabState.split(.sideBySide, kind: .claude, in: tab))
        let shell = try #require(project.tabState.split(.stacked, kind: .shell, in: tab))
        store.handle(hook(.userPromptSubmit, left, prompt: "Left work"))
        store.handle(hook(.userPromptSubmit, right, prompt: "Right work"))

        project.tabState.paneFocused(left)
        #expect(project.tabState.title(of: tab) == "Left work")
        project.tabState.paneFocused(right)
        #expect(project.tabState.title(of: tab) == "Right work")
        project.tabState.paneFocused(shell)
        #expect(project.tabState.title(of: tab) == "Right work")
        #expect(project.tabState.title(of: left) == "Left work")
        #expect(project.tabState.title(of: right) == "Right work")
    }

    // MARK: - Workspaces

    @Test("A workspace's first agent tab goes by the workspace, its session in the tooltip; others by their own")
    func workspaceTabs() async throws {
        let setup = await opened(workspaces: ["health-endpoint"])
        let (project, store) = (setup.project, setup.harness.store)
        let workspace = try #require(project.workspaces.first)
        let first = project.tabState.addTab(in: workspace.path, kind: .claude, start: .new(sessionID: UUID()))
        let second = project.tabState.addTab(in: workspace.path, kind: .claude, start: .new(sessionID: UUID()))
        let firstPane = try #require(first.agentPane)
        let secondPane = try #require(second.agentPane)
        #expect(await eventually { firstPane.command != nil && secondPane.command != nil })
        #expect(project.tabState.title(of: first) == workspace.name)
        #expect(project.tabState.titleTip(of: first) == nil)
        #expect(project.tabState.title(of: second) == "New session")

        store.handle(hook(.userPromptSubmit, firstPane, prompt: "Add /health endpoint"))
        store.handle(hook(.userPromptSubmit, secondPane, prompt: "Write a curl check"))
        #expect(project.tabState.title(of: first) == workspace.name)
        #expect(project.tabState.titleTip(of: first) == "\(workspace.name) · Add /health endpoint")
        #expect(project.tabState.title(of: second) == "Write a curl check")
        #expect(project.tabState.titleTip(of: second) == nil)

        project.tabState.rename(workspace, to: "health-check")
        #expect(project.tabState.title(of: first) == "health-check")
    }

    // MARK: - Saved

    @Test("The session's name is saved with the pane and shown after a restart until the session tells its own")
    func savedName() async throws {
        let setup = await opened()
        let (project, store) = (setup.project, setup.harness.store)
        let (tab, pane) = try await claudeTab(in: project)
        store.handle(hook(.userPromptSubmit, pane, prompt: "Fix login"))
        #expect(pane.persistedState.sessionName == "Fix login")

        project.tabState.close(tab, answer: .stop)
        project.tabState.reopenClosedTab()
        let reopened = try #require(project.activeTab)
        #expect(reopened !== tab)
        #expect(project.tabState.title(of: reopened) == "Fix login")
    }

    @Test("A pane saved before session names loads with none")
    func oldPaneState() throws {
        let json = #"{"kind":"claude","directory":"file:///repo/","sessionID":"s1"}"#
        let state = try JSONDecoder().decode(PaneState.self, from: Data(json.utf8))
        #expect(state.sessionID == "s1")
        #expect(state.sessionName == nil)
    }

    @Test("A tab's own name from an earlier version loads as its own name")
    func oldTabName() throws {
        let json = #"{"title":"api docs","content":{"pane":{"kind":"claude","directory":"file:///repo/"}}}"#
        let layout = try JSONDecoder().decode(TabLayout.self, from: Data(json.utf8))
        #expect(layout.title == "api docs")
    }
}
