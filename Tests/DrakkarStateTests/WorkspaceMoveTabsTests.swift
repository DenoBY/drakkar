import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The tabs of a workspace a move takes along")
struct WorkspaceMoveTabsTests {
    private static let session = "6f1c7a3e-2b4d-4e8f-9a01-3c5d7e9f1a2b"

    @Test(
        "A move closes the workspace's tabs, and opens them again in their order: claude on its session, a shell anew"
    )
    func tabsCloseAndOpenAgainInOrder() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix", "other"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first { $0.folderName == "fix" })
        let other = try #require(project.workspaces.first { $0.folderName == "other" })
        project.addTab(in: workspace.path, kind: .shell, start: nil)
        let claude = project.addTab(in: workspace.path, kind: .claude, start: .resume(sessionID: Self.session))
        project.split(.sideBySide, kind: .shell, in: claude)
        project.addTab(in: workspace.path, kind: .claude, start: nil)
        let kept = project.addTab(in: other.path, kind: .shell, start: nil)

        let moved = project.closeTabsForMove(of: workspace)

        #expect(
            moved == [
                MovedTab(kind: .shell),
                MovedTab(kind: .claude, sessionID: Self.session),
                // An agent that never wrote its transcript has no session to go on with.
                MovedTab(kind: .claude),
            ]
        )
        #expect(project.tabs(for: workspace).isEmpty)
        #expect(project.tabs.contains { $0 === kept })

        project.reopenMovedTabs(moved, at: other.path)
        let reopened = project.tabs(for: other).filter { $0 !== kept }
        #expect(reopened.map { $0.orderedPanes.map(\.kind) } == [[.shell], [.claude], [.claude]])
        #expect(reopened[1].agentPane?.sessionID == Self.session)
        #expect(reopened[2].agentPane?.sessionID != Self.session)
        #expect(project.activeTab === reopened.first)
    }

    @Test("An agent of the workspace that works makes the move stop it first")
    func aWorkingAgentIsStoppedFirst() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        #expect(!project.agentWorks(in: workspace))
        let tab = project.addTab(in: workspace.path, kind: .claude, start: .resume(sessionID: Self.session))
        let pane = try #require(tab.agentPane)
        pane.status = .working
        #expect(project.agentWorks(in: workspace))
    }
}
