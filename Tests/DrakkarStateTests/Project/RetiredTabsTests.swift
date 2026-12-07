import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The tabs of agents whose workspace was deleted, on real repositories: what stays, Resume and Undo.
@Suite("Retired tabs", .serialized, .hangGuard)
@MainActor
struct RetiredTabsTests {
    private static let session = "6f1c7a3e-2b4d-4e8f-9a01-3c5d7e9f1a2b"

    private struct Fixture {
        let disk: DiskWorkspaces
        let sessions: FakeSessions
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
    private func fixture(commit: Bool = false) async throws -> Fixture {
        let sessions = FakeSessions()
        let disk = try await DiskWorkspaces(sessions: { _ in sessions })
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "docs")
        if commit {
            try disk.write("docs.txt", "docs\n", in: workspace.path)
            try await disk.commitAll("docs", in: workspace.path)
            await project.refreshGit()
        }
        let shellTab = try #require(project.tabs(for: workspace).first)
        let tab = project.addTab(in: workspace.path, kind: .claude, start: .resume(sessionID: Self.session))
        let agent = try #require(tab.orderedPanes.first)
        let split = try #require(project.openShellOnTheRight())
        return Fixture(
            disk: disk,
            sessions: sessions,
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
        await review.beginDelete(fixture.workspace)
        await review.runDelete(choice: try review.deleteDialog().defaultChoice)
        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a deleted notice with Undo, got \(String(describing: review.notice))")
            throw CancellationError()
        }
        return undo
    }

    private func same(_ one: URL, _ other: URL) -> Bool {
        PathKey.normalized(one) == PathKey.normalized(other)
    }

    // MARK: - Delete

    @Test("Delete keeps every claude with its last screen and a deleted strip; shells and claude-less tabs close")
    func deleteRetires() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let tab = fixture.tab
        let agent = fixture.agent
        _ = try await delete(fixture)
        #expect(!fixture.disk.exists(fixture.workspace.path))
        #expect(!project.tabs.contains { $0 === fixture.shellTab })
        #expect(project.tabs.contains { $0 === tab })
        #expect(tab.orderedPanes.map(\.id) == [agent.id])
        #expect(tab.panes[fixture.split.id] == nil)
        let retirement = try #require(agent.retirement)
        #expect(retirement.title == "docs deleted")
        #expect(retirement.mergedInto == nil)
        #expect(tab.retirement?.note == "deleted")
        #expect(agent.statusWord == "deleted")
        #expect(agent.displayStatus == .idle)
        #expect(!agent.displayStatus.isFailure)
        #expect(project.title(of: tab) == "docs")
        #expect(project.workspace(of: tab).isMain)
        #expect(tab.savedLayout == nil)
        #expect(project.tabs(for: fixture.workspace).isEmpty)
    }

    @Test("A retired tab drops its unseen ring, and the project shows none for a retired tab")
    func retiredTabHasNoRing() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let tab = fixture.tab
        project.noteUnseen(.done, of: tab, from: fixture.agent)
        #expect(project.unseenEvent == .done)
        _ = try await delete(fixture)
        #expect(tab.retirement != nil)
        #expect(project.unseenEvent(of: tab) == nil)
        #expect(project.unseenEvent == nil)

        project.noteUnseen(.error, of: tab, from: fixture.agent)
        #expect(project.unseenEvent == nil)
    }

    @Test("A retired tab takes back its macOS notification and its notice, so no badge stays without a ring")
    func retiredTabClearsNotifications() async throws {
        let fixture = try await fixture()
        let app = fixture.disk.app
        let tab = fixture.tab
        let window = try #require(app.window(of: fixture.project))
        let notifier = try #require(app.services.notifier as? FakeNotifier)
        app.noticeCenter.post(
            .agent(AgentStateNotice(kind: .finished, place: "p · docs", body: "b")),
            category: .finished,
            from: NoticeSource(tab: tab.id),
            in: .project(window.id)
        )
        #expect(app.notices.count == 1)
        _ = try await delete(fixture)
        #expect(tab.retirement != nil)
        #expect(app.notices.isEmpty)
        let id = tab.id.uuidString
        #expect(await eventually { notifier.cleared.withLock { $0.contains(id) } })
    }

    @Test("Merge with Delete in Review keeps the agent with a merged strip")
    func mergeWithDeleteRetires() async throws {
        let fixture = try await fixture(commit: true)
        let review = fixture.review
        await review.beginMerge(fixture.workspace)
        await review.runMerge(.mergeCommit, deleteAfter: true)
        #expect(await eventually { !fixture.disk.exists(fixture.workspace.path) })
        let retirement = try #require(fixture.agent.retirement)
        #expect(retirement.title == "docs merged into main and deleted")
        #expect(retirement.mergedInto?.isParent == false)
        #expect(fixture.agent.statusWord == "merged")
        #expect(fixture.tab.retirement?.note == "merged into main and deleted")
    }

    @Test("A claude in an agent's copy inside the workspace stays under the copy's own name")
    func copyInsideRetires() async throws {
        let fixture = try await fixture(commit: true)
        let disk = fixture.disk
        let project = fixture.project
        let head = try await disk.git("rev-parse", "HEAD", in: fixture.workspace.path)
        let copy = try await disk.addClaudeCopy("agent-a1", base: head, in: disk.repo())
        await project.refreshGit()
        let copyTab = project.addTab(in: copy, kind: .claude, start: .resume(sessionID: UUID().uuidString.lowercased()))
        let review = fixture.review
        await review.beginDelete(fixture.workspace)
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedBusy = true
        await review.runDelete(choice: choice)
        #expect(!disk.exists(copy))
        #expect(copyTab.retirement?.title == "agent-a1 deleted")
        #expect(fixture.tab.retirement?.title == "docs deleted")
    }

    // MARK: - Undo

    @Test("Undo gives the tab back to the workspace: its claude is stopped, not exited, and Restart runs it")
    func undoStops() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let agent = fixture.agent
        let undo = try await delete(fixture)
        #expect(agent.retirement != nil)

        await fixture.review.undoDelete(undo)
        #expect(fixture.disk.exists(fixture.workspace.path))
        let restored = try #require(project.workspaces.first { same($0.path, fixture.workspace.path) })
        #expect(project.tabs(for: restored).contains { $0 === fixture.tab })
        #expect(agent.retirement == nil)
        #expect(agent.status == .stopped)
        #expect(agent.statusWord == "stopped")
        #expect(agent.exit != nil)
        #expect(!agent.displayStatus.isFailure)
        let generation = agent.generation
        project.restart(agent)
        #expect(await eventually { agent.generation > generation })
        #expect(agent.retirement == nil)
    }

    // MARK: - Resume

    @Test("Resume after a Delete resumes the session in main, in the same pane and tab, once the old claude ended")
    func resumeInMain() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let tab = fixture.tab
        let agent = fixture.agent
        _ = try await delete(fixture)
        let generation = agent.generation

        // Two processes must not write one transcript: Resume waits for the hung-up claude to end.
        let resuming = Task { await project.resumeRetired(agent) }
        for _ in 0..<20 { await Task.yield() }
        #expect(agent.retirement != nil)
        #expect(agent.generation == generation)
        project.paneExited(agent, code: 129)
        await resuming.value

        #expect(agent.retirement == nil)
        #expect(same(agent.directory, project.main.path))
        #expect(same(tab.workspacePath, project.main.path))
        #expect(project.mainTabs.contains { $0 === tab })
        #expect(tab.orderedPanes.map(\.id) == [agent.id])
        #expect(tab.customTitle == nil)
        #expect(project.title(of: tab) == ProjectStore.newSessionTitle)
        #expect(await eventually { agent.generation > generation })
        #expect(agent.sessionID == Self.session)
        let command = try #require(agent.command)
        #expect(same(command.directory, project.main.path))
        #expect(command.command?.contains("--resume \(Self.session)") == true)
        #expect(command.command?.contains("--fork-session") == false)
    }

    @Test("Return under the strip resumes, as the strip says")
    func returnResumes() async throws {
        let fixture = try await fixture()
        let agent = fixture.agent
        _ = try await delete(fixture)
        fixture.project.paneExited(agent, code: 129)
        fixture.project.paneRequestedClose(agent)
        #expect(await eventually { agent.retirement == nil })
        #expect(fixture.project.tabs.contains { $0 === fixture.tab })
    }

    @Test("A transcript that cannot be looked for keeps the tab retired, with a notice that says so")
    func resumeWithoutConnection() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let agent = fixture.agent
        _ = try await delete(fixture)
        project.paneExited(agent, code: 129)
        fixture.sessions.transcriptsUnknown.withLock { $0 = true }

        await project.resumeRetired(agent)
        #expect(
            project.notice
                == .failure(
                    title: "Not resumed",
                    detail: "Not connected — couldn't find this conversation's transcript. Try again."
                )
        )
        #expect(agent.retirement != nil)
    }

    @Test("A folder to resume in that cannot be looked for keeps the tab retired, with a notice that says so")
    func resumeWithoutFolder() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let agent = fixture.agent
        _ = try await delete(fixture)
        project.paneExited(agent, code: 129)
        fixture.disk.files.unknown.withLock { $0 = [PathKey.normalized(project.main.path)] }

        await project.resumeRetired(agent)
        #expect(
            project.notice
                == .failure(
                    title: "Not resumed",
                    detail: "Not connected — couldn't find the folder to resume in. Try again."
                )
        )
        #expect(agent.retirement != nil)
    }

    @Test("A tab closed while the folder to resume in is looked for is not resumed")
    func tabClosedWhileFolderIsLookedFor() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let agent = fixture.agent
        let tab = fixture.tab
        _ = try await delete(fixture)
        project.paneExited(agent, code: 129)
        let main = PathKey.normalized(project.main.path)
        fixture.disk.files.beforeAnswer.withLock { hook in
            hook = { url in
                guard PathKey.normalized(url) == main else { return }
                await MainActor.run {
                    project.activate(tab)
                    project.requestCloseFocusedPane(.prompt)
                }
            }
        }

        await project.resumeRetired(agent)
        #expect(!project.tabs.contains { $0 === tab })
        #expect(agent.retirement != nil)
        #expect(project.notice == nil)
    }

    @Test("A transcript that is not found keeps the tab retired, with the Not resumed notice")
    func resumeWithoutTranscript() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        let agent = fixture.agent
        _ = try await delete(fixture)
        project.paneExited(agent, code: 129)
        fixture.sessions.lostTranscripts.withLock { _ = $0.insert(Self.session) }
        let generation = agent.generation

        await project.resumeRetired(agent)
        #expect(
            project.notice
                == .failure(title: "Not resumed", detail: "The transcript of this conversation was not found.")
        )
        #expect(agent.retirement != nil)
        #expect(same(fixture.tab.workspacePath, fixture.workspace.path))
        #expect(agent.generation == generation)
    }

    @Test("Without claude the tab stays retired, with the reason")
    func resumeWithoutClaude() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        _ = try await delete(fixture)
        project.paneExited(fixture.agent, code: 129)
        fixture.disk.locator.missing.withLock { $0 = true }

        await project.resumeRetired(fixture.agent)
        #expect(project.notice == .failure(title: "Not resumed", detail: "claude was not found."))
        #expect(fixture.agent.retirement != nil)
    }

    @Test("Close tab closes the retired tab whole, without a question")
    func closeTab() async throws {
        let fixture = try await fixture()
        let project = fixture.project
        _ = try await delete(fixture)
        project.activate(fixture.tab)
        project.requestCloseFocusedPane(.prompt)
        #expect(project.dialog == nil)
        #expect(!project.tabs.contains { $0 === fixture.tab })
    }
}
