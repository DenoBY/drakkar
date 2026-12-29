import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

private typealias Taken = InboxPlanPoint.Taken

private func summary(
    _ id: String,
    title: String = "Fix the 500",
    in folder: URL,
    hoursAgo: Double = 1
) -> SessionSummary {
    SessionSummary(
        id: id,
        agent: .claude,
        cwd: folder,
        title: title,
        titleSource: .generated,
        branch: "main",
        messageCount: 4,
        startedAt: nil,
        updatedAt: Date().addingTimeInterval(-hoursAgo * 3600),
        isHeadless: false,
        transcript: URL(filePath: "/t/\(id).jsonl")
    )
}

/// A row of the Sessions list.
private func row(
    title: String = "Fix the 500",
    isFavourite: Bool = false,
    liveness: SessionLiveness = .ended,
    place: SessionPlace = .main
) -> SessionRow {
    SessionRow(
        summary: summary("s", title: title, in: URL(filePath: "/p", directoryHint: .isDirectory)),
        place: place,
        liveness: liveness,
        when: "",
        isFavourite: isFavourite
    )
}

@MainActor
extension PointAgent {
    /// Makes the transcripts of the point's session and of a newer one, which is the first row of the list.
    func listsSession() throws -> String {
        let session = try #require(taken?.sessionID)
        let harness = try #require(sessions)
        harness.summaries.withLock {
            $0 = [
                summary("newer", title: "Other work", in: project.main.path, hoursAgo: 0.5),
                summary(session, in: project.main.path),
            ]
        }
        return session
    }

    /// The sessions behind the project.
    private var sessions: FakeSessions? {
        project.services.sessions as? FakeSessions
    }

    /// Another agent in the point's tab, ahead of the point's and focused: what a first agent of the tab would find.
    func agentAheadInTab() async throws -> PaneModel {
        let tab = try #require(self.tab)
        let other = PaneModel(kind: .claude, directory: pane.directory)
        tab.insert(other, at: .left, of: pane.id)
        project.panePrograms.launch(other, start: .new())
        #expect(await eventually { other.command != nil })
        tab.focusedPaneID = other.id
        #expect(tab.agentPane === other)
        return other
    }

    /// The user is on another tab of the project, in another mode, with the Inbox over it.
    func userElsewhere() {
        project.tabState.activate(project.tabState.newTab(.shell))
        project.viewState.show(.backlog)
        project.viewState.openInbox()
    }

    func goes() async throws {
        try await inbox.goToAgent(ofItem: report, point: 0)
    }

    /// Fails unless the user is on the point's own pane now, with `pane` focused in its tab.
    func expectOnPane(_ pane: PaneModel, in project: ProjectStore, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(project.viewState.mode == .workspaces, sourceLocation: sourceLocation)
        #expect(!project.viewState.isInboxOpen, sourceLocation: sourceLocation)
        #expect(app.appWindows.window(of: project)?.selectedProject === project, sourceLocation: sourceLocation)
        #expect(project.activeTab === project.tab(of: pane), sourceLocation: sourceLocation)
        #expect(project.activeTab?.focusedPaneID == pane.id, sourceLocation: sourceLocation)
        #expect(project.viewState.sessionToShow == nil, sourceLocation: sourceLocation)
    }

    /// Fails unless the Sessions list of `project` holds `session` as its selected row, in view.
    func expectSessionShown(
        _ session: String,
        by store: SessionsStore,
        in project: ProjectStore,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        #expect(project.viewState.mode == .sessions, sourceLocation: sourceLocation)
        #expect(!project.viewState.isInboxOpen, sourceLocation: sourceLocation)
        #expect(
            await eventually {
                store.selectedID == session && store.listed?.rows.contains { $0.id == session } == true
            },
            sourceLocation: sourceLocation
        )
        let rows = store.listed?.rows ?? []
        #expect(store.selectedRow(in: rows)?.id == session, sourceLocation: sourceLocation)
        #expect(store.viewer == nil, sourceLocation: sourceLocation)
        #expect(project.viewState.sessionToShow == nil, sourceLocation: sourceLocation)
    }
}

extension InboxStoreTests {
    // MARK: - The link

    @Test("The link: main goes to the session, a workspace to itself unless it finished with no pane, Done nowhere")
    func linkOfEachPoint() {
        let main = Taken(project: "p", mainCheckout: Taken.MainCheckout(branch: "main"))
        let workspace = Taken(project: "p", workspace: "w", workspacePath: "/w")
        let statuses: [Taken.Status] = [.working, .needsYou, .finished]
        for status in statuses {
            for hasLivePane in [true, false] {
                var taken = main
                taken.status = status
                #expect(taken.link(hasLivePane: hasLivePane) == .session)
                taken = workspace
                taken.status = status
                let expected: Taken.Link = status == .finished && !hasLivePane ? .session : .workspace
                #expect(taken.link(hasLivePane: hasLivePane) == expected)
                taken.isMerged = true
                #expect(taken.link(hasLivePane: hasLivePane) == nil)
            }
        }
        #expect(Taken(project: "p", backlogTask: 1).link(hasLivePane: false) == nil)
    }

    @Test("The link of a workspace's finished point turns to the session as its pane closes")
    func linkFollowsThePane() async throws {
        let agent = try await agent(in: .newWorkspace, try AutomationsFixture())
        #expect(await agent.finishes())
        let taken = try #require(agent.taken)
        #expect(agent.inbox.link(of: taken) == .workspace)
        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        #expect(agent.inbox.link(of: taken) == .session)
    }

    // MARK: - A live pane

    @Test("Go to session while the project is being opened waits for its tabs: a live pane doesn't look closed")
    func goToWaitsForOpening() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        #expect(await agent.finishes())
        agent.userElsewhere()
        agent.project.tabState.startOpening()
        let going = Task { try await agent.goes() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(agent.project.viewState.mode == .backlog)
        #expect(agent.project.viewState.isInboxOpen)
        agent.project.tabState.finishOpening()
        try await going.value
        agent.expectOnPane(agent.pane, in: agent.project)
    }

    @Test("Go to session in main: the pane the point names, not the first agent of its tab; no Sessions")
    func goToLivePaneInMain() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        #expect(await agent.finishes())
        _ = try await agent.agentAheadInTab()
        agent.userElsewhere()
        try await agent.goes()
        agent.expectOnPane(agent.pane, in: agent.project)
    }

    @Test("Go to workspace: the pane the point names, not the first agent of its tab")
    func goToLivePaneInWorkspace() async throws {
        let agent = try await agent(in: .newWorkspace, try AutomationsFixture())
        agent.starts()
        #expect(await agent.arrives(at: .working))
        _ = try await agent.agentAheadInTab()
        agent.userElsewhere()
        try await agent.goes()
        agent.expectOnPane(agent.pane, in: agent.project)
    }

    @Test("Go to workspace of a finished agent whose pane is open: that pane, not the session")
    func goToFinishedPaneInWorkspace() async throws {
        let agent = try await agent(in: .newWorkspace, try AutomationsFixture())
        #expect(await agent.finishes())
        agent.userElsewhere()
        try await agent.goes()
        agent.expectOnPane(agent.pane, in: agent.project)
    }

    @Test("A pane with its program gone still is the agent's: the tab, with its Restart, not the session")
    func goToExitedPane() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        #expect(await agent.finishes())
        agent.project.panePrograms.paneExited(agent.pane, code: 0)
        agent.userElsewhere()
        try await agent.goes()
        agent.expectOnPane(agent.pane, in: agent.project)
    }

    // MARK: - After a restart

    @Test("After a reopen the pane has a new id: Go to session finds it by session and opens the project itself")
    func goToPaneAfterReopen() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .mainCheckout, fixture)
        #expect(await agent.finishes())
        let session = try #require(agent.taken?.sessionID)
        fixture.app.appWindows.closeProject(agent.project)
        #expect(fixture.app.appWindows.project(at: fixture.harness.root) == nil)

        try await agent.goes()

        let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
        let pane = try #require(project.mainTabs.first?.agentPane)
        #expect(pane !== agent.pane)
        #expect(pane.sessionID == session)
        agent.expectOnPane(pane, in: project)
        #expect(agent.taken?.sessionID == session)
    }

    @Test("A workspace's agent stopped by closing the project: Go to workspace opens it and finds its pane")
    func goToWorkspaceAfterReopen() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .newWorkspace, fixture)
        agent.starts()
        let session = try #require(agent.pane.sessionID)
        #expect(await agent.arrives(at: .working))
        fixture.harness.files.add(try #require(agent.taken?.workspacePath.map { URL(filePath: $0) }), .folder)
        fixture.app.appWindows.closeProject(agent.project)
        #expect(await agent.arrives(at: .needsYou))

        try await agent.goes()

        let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
        let workspace = try #require(project.workspaces.first)
        let pane = try #require(project.tabs(for: workspace).first?.agentPane)
        #expect(pane.sessionID == session)
        agent.expectOnPane(pane, in: project)
    }

    @Test("A project that went away and whose tab was closed before: it opens, then Sessions has the session")
    func goToSessionAfterReopenWithoutPane() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .mainCheckout, fixture)
        #expect(await agent.finishes())
        let session = try agent.listsSession()
        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        fixture.app.appWindows.closeProject(agent.project)

        try await agent.goes()

        let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
        #expect(project !== agent.project)
        let sessions = SessionsStore(project: project)
        sessions.resume()
        await agent.expectSessionShown(session, by: sessions, in: project)
        sessions.pause()
    }

    // MARK: - No pane

    @Test("Main, tab closed: Sessions with that session's row selected and in view, not the first row")
    func goToClosedSessionInMain() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        #expect(await agent.finishes())
        let session = try agent.listsSession()
        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        agent.project.viewState.openInbox()

        try await agent.goes()

        let sessions = SessionsStore(project: agent.project)
        sessions.resume()
        defer { sessions.pause() }
        await agent.expectSessionShown(session, by: sessions, in: agent.project)
        #expect(sessions.listed?.rows.first?.id != session)
    }

    @Test("Workspace, finished, tab closed: the link says session, and Sessions shows it")
    func goToClosedSessionInWorkspace() async throws {
        let agent = try await agent(in: .newWorkspace, try AutomationsFixture())
        #expect(await agent.finishes())
        let session = try agent.listsSession()
        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        await agent.inbox.writesEnded()
        #expect(agent.inbox.link(of: try #require(agent.taken)) == .session)
        agent.project.viewState.openInbox()

        try await agent.goes()

        let sessions = SessionsStore(project: agent.project)
        sessions.resume()
        defer { sessions.pause() }
        await agent.expectSessionShown(session, by: sessions, in: agent.project)
    }

    @Test("Favourites only hides the session: that filter goes, and the text that leaves it in view stays")
    func goToSessionTakesOffOnlyWhatHidesIt() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        #expect(await agent.finishes())
        let session = try agent.listsSession()
        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        let sessions = SessionsStore(project: agent.project)
        sessions.toggleFavourite("newer")
        sessions.filter = SessionFilter(text: "500", favouritesOnly: true)

        try await agent.goes()

        sessions.resume()
        defer { sessions.pause() }
        await agent.expectSessionShown(session, by: sessions, in: agent.project)
        #expect(sessions.filter == SessionFilter(text: "500"))
    }

    @Test("Sessions already on screen under the Inbox, reading a session: back to the list, on the asked row")
    func goToSessionWithModeOnScreen() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        #expect(await agent.finishes())
        let session = try agent.listsSession()
        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        agent.project.viewState.show(.sessions)
        let sessions = SessionsStore(project: agent.project)
        sessions.resume()
        defer { sessions.pause() }
        #expect(await eventually { sessions.listed?.rows.count == 2 })
        let other = try #require(sessions.listed?.rows.first { $0.id == "newer" })
        sessions.view(other.summary)
        #expect(sessions.viewer != nil)
        agent.project.viewState.openInbox()

        try await agent.goes()

        await agent.expectSessionShown(session, by: sessions, in: agent.project)
    }

    @Test("Asked again for the row already selected: it comes into view again, the reader may have scrolled away")
    func goToSessionAgainRevealsIt() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        #expect(await agent.finishes())
        let session = try agent.listsSession()
        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        let sessions = SessionsStore(project: agent.project)
        sessions.resume()
        defer { sessions.pause() }

        try await agent.goes()
        await agent.expectSessionShown(session, by: sessions, in: agent.project)
        let revealed = sessions.revealRequests
        #expect(revealed > 0)

        try await agent.goes()
        #expect(await eventually { sessions.revealRequests == revealed + 1 })
        #expect(sessions.selectedID == session)
    }

    @Test("No pane and not finished, in a workspace: its row in the Workspaces mode")
    func goToWorkspaceWithoutPane() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .newWorkspace, fixture)
        agent.starts()
        let was = try #require(agent.taken)
        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        var stranded = was
        stranded.paneID = UUID()
        stranded.sessionID = "gone"
        stranded.status = .needsYou
        agent.inbox.setTaken(stranded, point: 0, of: agent.report)
        let folder = try #require(was.workspacePath.map { URL(filePath: $0, directoryHint: .isDirectory) })
        fixture.harness.files.add(folder, .folder)
        agent.project.viewState.show(.backlog)
        agent.project.viewState.openInbox()

        try await agent.goes()

        #expect(agent.project.viewState.mode == .workspaces)
        #expect(!agent.project.viewState.isInboxOpen)
    }

    // MARK: - Refusals

    @Test("A closed project with its folder away: the reason, in the Inbox; nothing opens and the point stays")
    func goToProjectWithFolderAway() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .mainCheckout, fixture)
        #expect(await agent.finishes())
        let was = agent.taken
        fixture.app.appWindows.closeProject(agent.project)
        fixture.harness.files.add(fixture.harness.root, .file)

        let refusal = await #expect(throws: InboxActionError.self) { try await agent.goes() }

        #expect(refusal?.description.contains(fixture.harness.root.path(percentEncoded: false)) == true)
        #expect(refusal?.description.contains("isn't there") == true)
        #expect(fixture.app.appWindows.project(at: fixture.harness.root) == nil)
        #expect(agent.taken == was)
    }

    @Test("Go to workspace with its folder away: the reason, and the Inbox stays over what the user had")
    func goToWorkspaceWithFolderAway() async throws {
        let agent = try await agent(in: .newWorkspace, try AutomationsFixture())
        agent.starts()
        let was = try #require(agent.taken)
        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        var stranded = was
        stranded.paneID = UUID()
        stranded.sessionID = "gone"
        stranded.status = .needsYou
        agent.inbox.setTaken(stranded, point: 0, of: agent.report)
        agent.project.viewState.show(.backlog)
        agent.project.viewState.openInbox()

        let refusal = await #expect(throws: InboxActionError.self) { try await agent.goes() }

        #expect(refusal?.description.contains(try #require(was.workspacePath)) == true)
        #expect(agent.project.viewState.isInboxOpen)
        #expect(agent.project.viewState.mode == .backlog)
    }

    @Test("A transcript that is gone: the reason, not the first row of the list")
    func goToSessionWithTranscriptGone() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        #expect(await agent.finishes())
        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        agent.project.viewState.show(.backlog)
        agent.project.viewState.openInbox()

        let refusal = await #expect(throws: InboxActionError.self) { try await agent.goes() }

        #expect(refusal?.description.contains("gone") == true)
        #expect(agent.project.viewState.isInboxOpen)
        #expect(agent.project.viewState.mode == .backlog)
        #expect(agent.project.viewState.sessionToShow == nil)
    }

    @Test("Done has no link and goes nowhere")
    func goToNothingWhenDone() async throws {
        let agent = try await agent(in: .newWorkspace, try AutomationsFixture())
        #expect(await agent.finishes())
        var merged = try #require(agent.taken)
        merged.isMerged = true
        agent.inbox.setTaken(merged, point: 0, of: agent.report)
        agent.project.viewState.show(.backlog)
        agent.project.viewState.openInbox()
        let active = agent.project.activeTabID
        #expect(agent.inbox.link(of: merged) == nil)

        try await agent.goes()

        #expect(agent.project.viewState.mode == .backlog)
        #expect(agent.project.viewState.isInboxOpen)
        #expect(agent.project.activeTabID == active)
    }

    @Test("A session the list doesn't hold selects nothing and keeps the filters; leaving the mode forgets the ask")
    func askedSessionNotListed() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        #expect(await agent.finishes())
        _ = try agent.listsSession()
        let sessions = SessionsStore(project: agent.project)
        sessions.filter.text = "other"
        agent.project.viewState.showSession("nowhere")
        sessions.resume()
        #expect(await eventually { sessions.listed != nil })
        #expect(sessions.selectedID == nil)
        #expect(sessions.filter.text == "other")
        #expect(agent.project.viewState.sessionToShow == "nowhere")
        sessions.pause()
        #expect(agent.project.viewState.sessionToShow == nil)
    }

    // MARK: - What hides a row

    @Test("Showing a row takes off only the filters that hide it")
    func filterShowingARow() {
        let hidden = row()
        #expect(SessionFilter(text: "nope").showing(hidden) == SessionFilter())
        #expect(SessionFilter(text: "500").showing(hidden) == SessionFilter(text: "500"))
        #expect(SessionFilter(branch: .branch("other")).showing(hidden) == SessionFilter())
        #expect(SessionFilter(branch: .branch("main")).showing(hidden) == SessionFilter(branch: .branch("main")))
        #expect(SessionFilter(branch: .workspaces).showing(hidden) == SessionFilter())
        #expect(SessionFilter(liveOnly: true).showing(hidden) == SessionFilter())
        #expect(SessionFilter(favouritesOnly: true).showing(hidden) == SessionFilter())
        #expect(
            SessionFilter(favouritesOnly: true).showing(row(isFavourite: true)) == SessionFilter(favouritesOnly: true)
        )
        #expect(
            SessionFilter(liveOnly: true).showing(row(liveness: .elsewhere(status: .idle)))
                == SessionFilter(liveOnly: true)
        )
        #expect(SessionFilter(sdk: .without).showing(hidden) == SessionFilter(sdk: .without))
        #expect(SessionFilter(sdk: .only).showing(hidden) == SessionFilter())
        var headless = hidden
        headless.summary.isHeadless = true
        #expect(SessionFilter(sdk: .without).showing(headless) == SessionFilter())
        #expect(SessionFilter(sdk: .only).showing(headless) == SessionFilter(sdk: .only))
    }

    @Test("Each filter that is taken off really lets the row into the listing")
    func filterShowingLetsTheRowIn() {
        let target = row()
        let filters = [
            SessionFilter(text: "nope"),
            SessionFilter(branch: .workspaces),
            SessionFilter(liveOnly: true),
            SessionFilter(favouritesOnly: true),
            SessionFilter(sdk: .only),
            SessionFilter(text: "nope", branch: .branch("other"), liveOnly: true, favouritesOnly: true),
        ]
        for filter in filters {
            let listing = SessionListing(rows: [target], filter: filter, now: Date(), calendar: .current)
            #expect(listing.rows.isEmpty)
            let shown = SessionListing(rows: [target], filter: filter.showing(target), now: Date(), calendar: .current)
            #expect(shown.rows.map(\.id) == [target.id])
        }
    }
}
