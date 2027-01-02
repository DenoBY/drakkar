import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The tabs of a workspace a move takes along")
struct WorkspaceMoveTabsTests {
    private static let session = "6f1c7a3e-2b4d-4e8f-9a01-3c5d7e9f1a2b"

    @Test("The wait for a moved workspace ends once the store lists it; one never listed ends the wait empty")
    func waitForWorkspace() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix"]))
        let project = await harness.open()
        let path = harness.workspacePath("moved")
        let waiting = Task { await project.waitForWorkspace(at: path, within: .seconds(600)) }
        harness.git.repository.withLock { $0.workspaces.append("moved") }
        await project.refreshGit()
        #expect(await waiting.value?.path == path)
        #expect(await project.waitForWorkspace(at: harness.workspacePath("gone"), within: .zero) == nil)
    }

    @Test("A move closes the workspace's tabs and opens them again in their order, split as they were")
    func tabsCloseAndOpenAgainInOrder() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix", "other"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first { $0.folderName == "fix" })
        let other = try #require(project.workspaces.first { $0.folderName == "other" })
        project.tabState.addTab(in: workspace.path, kind: .shell, start: nil)
        let claude = project.tabState.addTab(in: workspace.path, kind: .claude, start: .resume(sessionID: Self.session))
        claude.rename("review")
        let shell = try #require(project.tabState.split(.stacked, kind: .shell, in: claude))
        shell.directory = workspace.path.appending(path: "src", directoryHint: .isDirectory)
        project.tabState.addTab(in: workspace.path, kind: .claude, start: nil)
        let kept = project.tabState.addTab(in: other.path, kind: .shell, start: nil)

        let moved = project.closeTabsForMove(of: workspace)

        let folder = workspace.path
        #expect(
            moved == [
                MovedTab(kind: .shell, workspace: folder),
                MovedTab(
                    title: "review",
                    content: .split(
                        SplitLayout(
                            axis: .stacked,
                            first: .pane(PaneState(kind: .claude, directory: folder, sessionID: Self.session)),
                            second: .pane(PaneState(kind: .shell, directory: shell.directory))
                        )
                    ),
                    workspace: folder
                ),
                // An agent that never wrote its transcript has no session to go on with.
                MovedTab(kind: .claude, workspace: folder),
            ]
        )
        #expect(project.tabs(for: workspace).isEmpty)
        #expect(project.tabs.contains { $0 === kept })

        project.reopenMovedTabs(moved, at: other.path)
        let reopened = project.tabs(for: other).filter { $0 !== kept }
        #expect(reopened.map { $0.orderedPanes.map(\.kind) } == [[.shell], [.claude, .shell], [.claude]])
        #expect(reopened[1].agentPane?.sessionID == Self.session)
        #expect(reopened[1].customTitle == "review")
        #expect(
            reopened[1].orderedPanes.last?.directory == other.path.appending(path: "src", directoryHint: .isDirectory)
        )
        #expect(reopened[2].agentPane?.sessionID != Self.session)
        #expect(project.activeTab === reopened.first)
    }

    @Test("A tab whose conversation stayed on the old machine opens with a new one; the others go on")
    func tabsOfAnAgentWhoseSessionsStayed() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix", "other"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first { $0.folderName == "fix" })
        let other = try #require(project.workspaces.first { $0.folderName == "other" })
        let codex = "019b57a8-3c1d-7f02-9c55-000000000001"
        project.tabState.addTab(in: workspace.path, kind: .codex, start: .resume(sessionID: codex))
        project.tabState.addTab(in: workspace.path, kind: .claude, start: .resume(sessionID: Self.session))
        let moving = await project.movingSessions(of: workspace)
        #expect(moving.inTabs == 2 && moving.tabsOfAgent[.codex] == 1)

        let moved = project.closeTabsForMove(of: workspace)
        project.reopenMovedTabs(moved, at: other.path, withoutSessionsOf: [.codex])
        let panes = project.tabs(for: other).compactMap(\.agentPane)
        #expect(panes.map(\.kind) == [.codex, .claude])
        #expect(panes.first?.sessionID != codex && panes.last?.sessionID == Self.session)
    }

    @Test("An agent of the workspace that works makes the move stop it first")
    func aWorkingAgentIsStoppedFirst() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        #expect(!project.agentWorks(in: workspace))
        let tab = project.tabState.addTab(in: workspace.path, kind: .claude, start: .resume(sessionID: Self.session))
        let pane = try #require(tab.agentPane)
        pane.status = .working
        #expect(project.agentWorks(in: workspace))
    }
}
