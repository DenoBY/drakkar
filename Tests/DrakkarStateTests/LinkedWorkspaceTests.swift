import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@Suite("Linked workspace")
@MainActor
struct LinkedWorkspaceTests {
    private static let frontRoot = URL(filePath: "/projects/frontend/", directoryHint: .isDirectory)
    private static let frontTree = URL(filePath: "/links/ws-3/frontend/", directoryHint: .isDirectory)

    /// A harness with workspace `ws-3`, linked to a worktree of another project when `linked`.
    private func open(linked: Bool = true) async -> (Harness, ProjectStore) {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-3"]))
        let project = await harness.open()
        if linked {
            harness.store.links = [
                WorkspaceLink(
                    name: "ws-3",
                    branch: "feature/auth",
                    primary: harness.root,
                    members: [
                        WorkspaceLink.Member(projectRoot: harness.root, worktree: project.workspaces[0].path, base: "main"),
                        WorkspaceLink.Member(projectRoot: Self.frontRoot, worktree: Self.frontTree, base: "develop"),
                    ]
                )
            ]
        }
        return (harness, project)
    }

    @Test("A workspace is found in its link by path, and gets the other members as linked directories")
    func linkedDirectories() async {
        let (harness, project) = await open()
        let workspace = project.workspaces[0]
        #expect(harness.store.link(of: workspace)?.name == "ws-3")
        #expect(harness.store.linkedDirectories(for: workspace) == [Self.frontTree])
        #expect(harness.store.linkedDirectories(for: project.main).isEmpty)
    }

    @Test("Panes of a linked workspace get the other members' paths")
    func paneEnvironment() async {
        let (harness, project) = await open()
        defer { withExtendedLifetime(harness) {} }
        let shell = project.addTab(in: project.workspaces[0].path, kind: .shell, start: nil).orderedPanes.first
        let environment = shell?.command?.environment ?? [:]
        #expect(environment["DRAKKAR_WORKSPACE"] == "ws-3")
        #expect(environment["DRAKKAR_WORKSPACE_INDEX"] == "3")
        #expect(environment["DRAKKAR_LINKED_FRONTEND"] == "/links/ws-3/frontend")
    }
}
