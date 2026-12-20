import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Saved layouts")
struct SavedLayoutTests {
    private static func shellTab(_ title: String, in folder: URL) -> TabLayout {
        TabLayout(title: title, content: .pane(PaneState(kind: .shell, directory: folder)))
    }

    /// A saved state with one window showing the project of `harness`, with `workspaces` tabs.
    private static func save(_ workspaces: [WorkspaceLayout], root: URL? = nil, in harness: Harness) -> ProjectLayout {
        let layout = ProjectLayout(root: root ?? harness.root, workspaces: workspaces)
        harness.appState.saved.withLock {
            $0 = AppState(windows: [WindowLayout(projects: [layout], selectedProject: layout.root)])
        }
        return layout
    }

    @Test("Tabs of a workspace git did not list at launch are saved as they were and open once it is listed")
    func unlistedWorkspace() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let folder = harness.root.appending(path: ".worktrees/ws-1", directoryHint: .isDirectory)
        let saved = WorkspaceLayout(path: folder, tabs: [Self.shellTab("server", in: folder)], selectedTab: 0)
        _ = Self.save([saved], in: harness)
        harness.worktrees.failList.withLock { $0 = true }
        await harness.store.start(launchDirectory: nil)
        let project = try #require(harness.store.appWindows.projects.first)
        #expect(project.tabs.isEmpty)
        #expect(harness.store.stateKeeper.snapshot().windows.first?.projects.first?.workspaces == [saved])

        harness.worktrees.failList.withLock { $0 = false }
        await project.refreshGit()
        #expect(project.tabs.map(\.customTitle) == ["server"])
        #expect(project.tabState.unplacedLayouts.isEmpty)
    }

    @Test("Tabs of a workspace git no longer lists at all are dropped, as for a workspace removed meanwhile")
    func removedWorkspace() async throws {
        let harness = Harness()
        let folder = harness.root.appending(path: ".worktrees/ws-7", directoryHint: .isDirectory)
        _ = Self.save([WorkspaceLayout(path: folder, tabs: [Self.shellTab("old", in: folder)])], in: harness)
        await harness.store.start(launchDirectory: nil)
        let project = try #require(harness.store.appWindows.projects.first)
        // Restored after the load's own refresh: the next one tells it is gone for good.
        await project.refreshGit()
        #expect(project.tabState.unplacedLayouts.isEmpty)
        #expect(harness.store.stateKeeper.snapshot().windows.first?.projects.first?.workspaces.isEmpty == true)
    }

    @Test("A project whose folder is missing at launch keeps its tabs for when it opens again")
    func missingFolder() async throws {
        let harness = Harness()
        let gone = URL(filePath: "/Volumes/Backup/sundial/", directoryHint: .isDirectory)
        let layout = Self.save(
            [WorkspaceLayout(path: gone, tabs: [Self.shellTab("logs", in: gone)])],
            root: gone,
            in: harness
        )
        await harness.store.start(launchDirectory: nil)
        #expect(harness.store.appWindows.windows.isEmpty)
        #expect(harness.store.stateKeeper.snapshot().closedProjects == [layout])
    }

    @Test("A project closed while it still loads keeps its saved tabs and opens none")
    func closedWhileLoading() async throws {
        let harness = Harness()
        let saved = WorkspaceLayout(path: harness.root, tabs: [Self.shellTab("build", in: harness.root)])
        await harness.store.start(launchDirectory: nil)
        harness.store.knownProjects.keepLayouts([ProjectLayout(root: harness.root, workspaces: [saved])])
        harness.worktrees.beforeList.withLock { hook in
            hook = {
                guard let project = harness.store.appWindows.projects.first else { return }
                harness.store.appWindows.closeProject(project)
            }
        }
        let project = await harness.store.opened(harness.root)
        #expect(project.tabs.isEmpty)
        #expect(harness.store.stateKeeper.snapshot().closedProjects.first?.workspaces == [saved])
    }

    @Test("A repository check git failed leaves the project unchecked, not a plain folder, and asks again")
    func failedRepositoryCheck() async {
        let harness = Harness()
        harness.git.failsRepositoryCheck.withLock { $0 = true }
        let project = await harness.open()
        #expect(project.repository == .unknown)
        #expect(project.watch.repositoryRetry != nil)

        harness.git.failsRepositoryCheck.withLock { $0 = false }
        await project.refreshRepository()
        #expect(project.repository == .git(hasCommits: true))
        harness.store.appWindows.closeProject(project)
        #expect(project.watch.repositoryRetry == nil)
    }

    @Test("Quitting before the launch ends leaves the saved state as it was")
    func quitBeforeReady() async {
        let harness = Harness()
        let layout = Self.save(
            [WorkspaceLayout(path: harness.root, tabs: [Self.shellTab("a", in: harness.root)])],
            in: harness
        )
        await harness.store.shutdown()
        #expect(harness.appState.saved.withLock { $0?.windows.first?.projects } == [layout])
    }

    @Test("A save still being written at quit lands before the state of the quit, not over it")
    func quitWhileSaving() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        harness.appState.holdsNextSave.withLock { $0 = true }
        harness.store.panels.resizeSidebar(to: 200)
        #expect(await eventually { harness.appState.isHoldingSave })
        let slowWrite = harness.store.stateKeeper.stateWrite

        harness.store.panels.resizeSidebar(to: 300)
        let quitting = Task { await harness.store.shutdown() }
        // The quit's write is made while the slow one still waits.
        #expect(await eventually { harness.store.stateKeeper.stateWrite != slowWrite })
        harness.appState.releaseHeldSave()
        await quitting.value
        #expect(harness.appState.saved.withLock { $0?.panels.sidebarWidth } == 300)
    }

    @Test("Saved tabs of a project removed from Welcome are forgotten at launch once its folder is gone")
    func removedProjectFolderGone() async throws {
        let harness = Harness()
        let gone = URL(filePath: "/Volumes/Old/removed/", directoryHint: .isDirectory)
        let kept = harness.root
        let tab = { (root: URL) in WorkspaceLayout(path: root, tabs: [Self.shellTab("t", in: root)]) }
        harness.appState.saved.withLock {
            $0 = AppState(closedProjects: [
                ProjectLayout(root: gone, workspaces: [tab(gone)]),
                ProjectLayout(root: kept, workspaces: [tab(kept)]),
            ])
        }
        await harness.store.start(launchDirectory: nil)
        #expect(harness.store.stateKeeper.snapshot().closedProjects.map(\.root) == [kept])
    }

    @Test("Remove from list keeps the project's saved tabs: Open folder brings them back")
    func removeKeepsTabs() async throws {
        let harness = Harness()
        let project = await harness.open()
        project.tabState.newTab(.shell)
        harness.store.appWindows.closeProject(project)
        harness.store.knownProjects.removeKnownProject(harness.root)
        #expect(harness.store.knownProjects.all.isEmpty)
        let reopened = await harness.store.opened(harness.root)
        #expect(reopened.tabs.count == 1)
    }

    @Test("Tabs opened in an agent's copy or an external worktree are saved and come back")
    func copiesTabsSaved() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        harness.addAgentCopy("agent-a", parent: harness.root)
        let project = await harness.open()
        let external = try #require(project.externalWorktrees.first)
        let agentCopy = try #require(project.agentWorktrees(of: project.main).first)
        project.tabState.addTab(in: agentCopy.path, kind: .shell, start: nil).rename("copy")
        project.tabState.addTab(in: external.path, kind: .shell, start: nil).rename("external")
        let saved = try #require(harness.store.stateKeeper.snapshot().windows.first?.projects.first)
        #expect(saved.workspaces.map(\.path) == [agentCopy.path, external.path])

        harness.store.appWindows.closeProject(project)
        let reopened = await harness.store.opened(harness.root)
        #expect(Set(reopened.tabs.compactMap(\.customTitle)) == ["copy", "external"])
    }

    @Test("A tab kept running in the background is saved so and comes back out of the strip")
    func backgroundTabSaved() async throws {
        let harness = Harness()
        let project = await harness.open()
        let kept = project.tabState.newTab(.shell)
        project.tabState.newTab(.shell)
        project.tabState.close(kept, answer: .keepRunning)
        let saved = try #require(harness.store.stateKeeper.snapshot().windows.first?.projects.first?.workspaces.first)
        #expect(saved.tabs.map(\.inBackground) == [true, nil])

        harness.store.appWindows.closeProject(project)
        let reopened = await harness.store.opened(harness.root)
        #expect(reopened.tabs.map(\.isOpen) == [false, true])
        #expect(reopened.openTabs.count == 1)
    }

    @Test("⇧⌘T brings a closed tab back with the name the user gave it")
    func reopenKeepsName() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.shell)
        tab.rename("server")
        project.tabState.close(tab, answer: .stop)
        project.tabState.reopenClosedTab()
        #expect(project.tabs.map(\.customTitle) == ["server"])
    }
}
