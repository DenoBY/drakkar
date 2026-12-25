import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@Suite("Copy folders: files tree, sessions, checkout marks")
@MainActor
struct CopyFoldersTests {
    @Test(
        "The tree hides the worktrees nested in a copy and, in the main checkout, the in-repository workspaces folder"
    )
    func hiddenPaths() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        harness.inventory.nested.withLock { $0[harness.root] = [".claude/worktrees/agent-a"] }
        let project = await harness.open()
        let files = FilesStore(
            project: project,
            services: FilesServices(files: FakeProjectFiles(), languageServers: { _ in NoLanguageServers() })
        )
        #expect(files.hiddenPaths(of: project.main.path) == [".claude/worktrees/agent-a", ".worktrees"])
        #expect(files.hiddenPaths(of: harness.workspacePath("ws-1")).isEmpty)
    }

    @Test("Sessions scope: the project's folder under the root, links, the in-repository folder and the agent's copies")
    func sessionScope() async {
        let harness = Harness(repository: FakeRepository())
        let project = await harness.open()
        let legacy = harness.root.appending(path: ".worktrees", directoryHint: .isDirectory)
        let agents = harness.root.appending(path: ".claude/worktrees", directoryHint: .isDirectory)
        #expect(project.sessionScope.workspacesFolders == [legacy, agents])

        let root = URL(filePath: "/tmp/drakkar-worktrees", directoryHint: .isDirectory)
        project.watch.worktreeLayout = WorktreeLayout(root: root, repoKey: "app-1a2b")
        #expect(
            project.sessionScope.workspacesFolders == [
                root.appending(path: "app-1a2b", directoryHint: .isDirectory),
                root.appending(path: "links", directoryHint: .isDirectory),
                legacy,
                agents,
            ]
        )
    }

    @Test("A branch held by an agent's copy or an external worktree is marked like a workspace branch")
    func branchHolders() async {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        harness.addAgentCopy("agent-a", parent: harness.root)
        let project = await harness.open()
        let holders = project.branchHolders
        #expect(holders["worktree-agent-a"] == "agent-a")
        #expect(holders["worktree-ws-1"] != nil)
        #expect(holders.count == project.copies.compactMap(\.branch).count)
    }
}
