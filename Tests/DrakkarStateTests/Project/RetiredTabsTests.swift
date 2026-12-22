import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The tabs of a workspace that is deleted, on real repositories: they close, and Undo opens its agents' tabs again.
@Suite("Retired tabs", .serialized, .hangGuard)
@MainActor
struct RetiredTabsTests {
    private static let session = "6f1c7a3e-2b4d-4e8f-9a01-3c5d7e9f1a2b"

    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let workspace: WorkspaceModel
        /// The workspace's own tab, a shell.
        let shellTab: TabModel
        /// A tab with the agent and a shell split beside it.
        let tab: TabModel
        let agent: PaneModel
        let split: PaneModel

        var review: ReviewStore { disk.center.store(for: project) }
    }

    /// A repository with the workspace `docs` that has a shell tab and a tab with claude and a shell.
    private func fixture(
        commit: Bool = false,
        start: AgentStart = .resume(sessionID: session)
    ) async throws -> Fixture {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "docs")
        if commit {
            try disk.write("docs.txt", "docs\n", in: workspace.path)
            try await disk.commitAll("docs", in: workspace.path)
            await project.refreshGit()
        }
        let shellTab = try #require(project.tabs(for: workspace).first)
        let tab = project.tabState.addTab(in: workspace.path, kind: .claude, start: start)
        let agent = try #require(tab.orderedPanes.first)
        let split = try #require(project.tabState.openShellOnTheRight())
        return Fixture(
            disk: disk,
            project: project,
            workspace: workspace,
            shellTab: shellTab,
            tab: tab,
            agent: agent,
            split: split
        )
    }

    /// Deletes the workspace through Review's dialog and returns the notice's Undo.
    private func delete(_ fixture: Fixture) async throws -> DeleteUndo {
        let review = fixture.review
        await review.finish.beginDelete(fixture.workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a deleted notice with Undo, got \(String(describing: review.notice))")
            throw CancellationError()
        }
        return undo
    }

    /// The tab of the workspace whose first pane has the id `id`, once Undo brought it back.
    private func restoredTab(of id: UUID, in fixture: Fixture) throws -> TabModel {
        let workspace = try #require(fixture.project.workspaces.first { same($0.path, fixture.workspace.path) })
        return try #require(fixture.project.tabs(for: workspace).first { $0.orderedPanes.first?.id == id })
    }

    private func same(_ one: URL, _ other: URL) -> Bool {
        PathKey.normalized(one) == PathKey.normalized(other)
    }

    // MARK: - Delete

    @Test("Delete closes every tab of the workspace, those of agents too")
    func deleteCloses() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        _ = try await delete(fixture)
        #expect(!fixture.disk.exists(fixture.workspace.path))
        #expect(!project.tabs.contains { $0 === fixture.shellTab })
        #expect(!project.tabs.contains { $0 === fixture.tab })
        #expect(!project.tabs.flatMap(\.orderedPanes).contains { $0.id == fixture.agent.id })
        #expect(project.tabs(for: fixture.workspace).isEmpty)
    }

    @Test("Delete ends the agent while its tab is still open, so its terminal is found to hang up")
    func deleteEndsTheAgentFirst() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        var endedInTab: [UUID] = []
        fixture.disk.terminals.end = { pane, _ in
            if project.tab(of: pane) != nil { endedInTab.append(pane.id) }
        }
        _ = try await delete(fixture)
        #expect(endedInTab == [fixture.agent.id])
    }

    @Test("A closed tab takes back its macOS notification and its notice")
    func deleteClearsNotifications() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        let tab = fixture.tab
        let window = try #require(app.appWindows.window(of: fixture.project))
        let notifier = try #require(app.services.notifier as? FakeNotifier)
        app.noticeCenter.post(
            .agent(AgentStateNotice(kind: .finished, agent: .claude, place: "p · docs", body: "b")),
            category: .finished,
            from: NoticeSource(tab: tab.id),
            in: .project(window.id)
        )
        #expect(app.notices.count == 1)
        _ = try await delete(fixture)
        #expect(app.notices.isEmpty)
        let id = tab.id.uuidString
        #expect(await eventually { notifier.cleared.withLock { $0.contains(id) } })
    }

    @Test("Merge with Delete in Review closes the agent's tab")
    func mergeWithDeleteCloses() async throws {
        let fixture = try await fixture(commit: true)
        let review = fixture.review
        await review.finish.beginMerge(fixture.workspace)
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        #expect(await eventually { !fixture.disk.exists(fixture.workspace.path) })
        #expect(!fixture.project.tabs.contains { $0 === fixture.tab })
    }

    @Test("A claude in an agent's copy inside the workspace closes with it")
    func copyInsideCloses() async throws {
        let fixture = try await fixture(commit: true)
        let disk = fixture.disk
        let project = fixture.project
        let head = try await disk.git("rev-parse", "HEAD", in: fixture.workspace.path)
        let copy = try await disk.addClaudeCopy("agent-a1", base: head, in: disk.repo())
        await project.refreshGit()
        let copyTab = project.tabState.addTab(
            in: copy,
            kind: .claude,
            start: .resume(sessionID: UUID().uuidString.lowercased())
        )
        let review = fixture.review
        await review.finish.beginDelete(fixture.workspace)
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedBusy = true
        await review.finish.runDelete(choice: choice)
        #expect(!disk.exists(copy))
        #expect(!project.tabs.contains { $0 === copyTab })
        #expect(!project.tabs.contains { $0 === fixture.tab })
    }

    // MARK: - Undo

    @Test("Undo opens the agent's tab again with the same pane and session, stopped, without starting it")
    func undoReopensStopped() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let agent = fixture.agent
        let undo = try await delete(fixture)
        let active = project.activeTabID

        await fixture.review.finish.undoDelete(undo)
        #expect(fixture.disk.exists(fixture.workspace.path))
        let tab = try restoredTab(of: agent.id, in: fixture)
        #expect(tab.orderedPanes.map(\.id) == [agent.id])
        let pane = try #require(tab.orderedPanes.first)
        #expect(pane.kind == .claude)
        #expect(pane.sessionID == Self.session)
        #expect(pane.hasTranscript)
        #expect(pane.status == .stopped)
        #expect(pane.statusWord == "stopped")
        #expect(pane.exit != nil)
        #expect(!pane.displayStatus.isFailure)
        #expect(pane.command == nil)
        #expect(pane.launch.waiting == nil)
        #expect(project.tabs.last === tab)
        #expect(project.activeTabID == active)
        #expect(tab.savedLayout != nil)
    }

    @Test("Undo opens the agents' tabs in their order, with their titles, at the end of the strip")
    func undoKeepsOrderAndTitles() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let second = project.tabState.addTab(
            in: fixture.workspace.path,
            kind: .claude,
            start: .resume(sessionID: UUID().uuidString.lowercased())
        )
        project.tabState.rename(second, to: "Second")
        let secondAgent = try #require(second.orderedPanes.first)
        let undo = try await delete(fixture)
        let mainTab = project.tabState.addTab(in: project.main.path, kind: .shell, start: nil)

        await fixture.review.finish.undoDelete(undo)
        let first = try restoredTab(of: fixture.agent.id, in: fixture)
        let next = try restoredTab(of: secondAgent.id, in: fixture)
        #expect(project.tabs.suffix(3).map(\.id) == [mainTab.id, first.id, next.id])
        #expect(first.customTitle == nil)
        #expect(next.customTitle == "Second")
    }

    @Test("Restart in a reopened tab goes on with the same session")
    func restartResumes() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let undo = try await delete(fixture)
        await fixture.review.finish.undoDelete(undo)
        let pane = try #require(try restoredTab(of: fixture.agent.id, in: fixture).orderedPanes.first)

        project.panePrograms.restart(pane)
        #expect(await eventually { pane.command != nil })
        let command = try #require(pane.command?.command)
        #expect(command.contains("--resume \(Self.session)"))
        #expect(!command.contains("--fork-session"))
        #expect(pane.sessionID == Self.session)
    }

    @Test("Restart in a reopened tab whose agent had no transcript starts a new session")
    func restartWithoutTranscriptStartsAnew() async throws {
        let session = UUID()
        let fixture = try await fixture(start: .new(sessionID: session))
        let project = fixture.project
        let undo = try await delete(fixture)
        await fixture.review.finish.undoDelete(undo)
        let pane = try #require(try restoredTab(of: fixture.agent.id, in: fixture).orderedPanes.first)
        #expect(!pane.hasTranscript)

        project.panePrograms.restart(pane)
        #expect(await eventually { pane.command != nil })
        let command = try #require(pane.command?.command)
        #expect(!command.contains("--resume"))
        #expect(pane.sessionID != session.uuidString.lowercased())
    }

    @Test("Once the batch's Undo is over, its Undo opens no tab")
    func batchGoneOpensNothing() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let undo = try await delete(fixture)
        fixture.disk.app.batchGone(undo.batch)

        await fixture.review.finish.undoDelete(undo)
        #expect(fixture.disk.exists(fixture.workspace.path))
        #expect(!project.tabs.flatMap(\.orderedPanes).contains { $0.id == fixture.agent.id })
    }

    @Test("Undo opens no tab in a folder a Delete started meanwhile is taking")
    func undoOpensNothingWhereADeleteRuns() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let folder = fixture.workspace.path
        let undo = try await delete(fixture)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        project.removals.removingWorktrees.insert(PathKey.normalized(folder))

        await fixture.disk.app.deletes.restoreRetiredTabs(batch: undo.batch, in: [folder])
        #expect(!project.tabs.flatMap(\.orderedPanes).contains { $0.id == fixture.agent.id })
        #expect(project.tabs(for: fixture.workspace).isEmpty)
    }

    @Test("Undo opens no tab in a folder a later Delete put in the trash meanwhile")
    func undoOpensNothingWhereALaterDeleteWent() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let folder = fixture.workspace.path
        let branch = try #require(fixture.workspace.branch)
        let undo = try await delete(fixture)
        let trash = fixture.disk.app.workspaceTrash.trash
        let record = try #require(trash.holding(branch: branch, in: fixture.disk.repo())?.record)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        trash.keepElsewhere([record], batch: UUID())

        await fixture.disk.app.deletes.restoreRetiredTabs(batch: undo.batch, in: [folder])
        #expect(!project.tabs.flatMap(\.orderedPanes).contains { $0.id == fixture.agent.id })
    }

    @Test("A removal that put nothing in the trash keeps no tab for an Undo it does not offer")
    func removalWithoutTrashKeepsNoTabs() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let batch = UUID()
        let folder = fixture.workspace.path
        project.tabState.retireTabs(at: [PathKey.normalized(folder)], batch: batch)
        #expect(project.tabState.retired[batch] != nil)
        _ = try await fixture.disk.git("worktree", "remove", "--force", folder.path, in: fixture.disk.repo())
        #expect(!fixture.disk.exists(folder))

        await fixture.disk.app.deletes.restoreRetiredTabs(batch: batch, in: [folder])
        #expect(project.tabState.retired.isEmpty)
    }

    @Test("A merged child the host removed without the trash keeps no tab for an Undo it does not offer")
    func mergedChildWithoutTrashKeepsNoTabs() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let app = fixture.disk.app
        let batch = UUID()
        let folder = fixture.workspace.path
        let key = PathKey.normalized(folder)
        project.removals.removingMerged[key] = RemovingMerged(
            name: fixture.workspace.name,
            into: project.mainName,
            batch: batch,
            folders: [folder]
        )
        project.tabState.retireTabs(at: [key], batch: batch)
        #expect(project.tabState.retired[batch] != nil)
        _ = try await fixture.disk.git("worktree", "remove", "--force", folder.path, in: fixture.disk.repo())

        await app.deletes.takeMerged(
            DeleteEnded(
                project: project.project.root,
                workspace: folder,
                name: fixture.workspace.name,
                caller: fixture.agent.agentID,
                folders: [folder],
                outcome: .removed(result: RemovalResult(), batch: batch)
            )
        )
        #expect(project.tabState.retired.isEmpty)
    }

    // MARK: - Server places

    @Test("A server place's tab closed by a removal opens again when its folder stays there")
    func serverPlaceReopens() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        server.answers(harness, try await server.add(to: harness, project: project))
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let workspace = place.workspaces[0]
        let tab = place.tabState.addTab(in: workspace.path, kind: .defaultAgent, start: .new(sessionID: UUID()))
        let agent = try #require(tab.orderedPanes.first)
        let batch = UUID()

        place.tabState.retireTabs(at: [PathKey.normalized(workspace.path)], batch: batch)
        #expect(!place.tabs.contains { $0 === tab })

        server.files.add(workspace.path, .folder)
        await harness.store.deletes.restoreRetiredTabs(batch: batch, in: [workspace.path])
        let restored = try #require(place.tabs.first { $0.orderedPanes.first?.id == agent.id })
        #expect(restored.orderedPanes.first?.status == .stopped)
        #expect(restored.orderedPanes.first?.command == nil)
        await server.client.disconnect()
    }
}
