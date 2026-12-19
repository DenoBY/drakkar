import DrakkarCore
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("A worktree left behind in a project of a folder of several repositories")
struct LeftBehindWorktreeTests {
    @Test("The folder finds the workspace its project's hidden store lists, once the projects are read again")
    func listedByAMember() async throws {
        let folder = try BenchProject(name: "shop")
        defer { folder.remove() }
        for name in ["api", "web"] {
            try await folder.run(["init", "-q", "-b", "main", name])
            try await folder.run(["-C", name, "commit", "-q", "--allow-empty", "-m", "initial"])
        }
        let root = folder.store
        await root.refreshRepository()
        defer { root.members.forEach { $0.close() } }
        let web = try #require(root.rootRepositories.first { $0.project.name == "web" }?.store)
        let layout = try #require(web.watch.worktreeLayout)
        let worktree = layout.workspacesFolder(project: web.project.root).appending(path: "ws-9")
        try await folder.run(["-C", "web", "worktree", "add", "-q", "-b", "ws-9", worktree.path(percentEncoded: false)])
        #expect(root.listedWorkspace(at: [worktree]) == nil)

        await root.refreshGitWithMembers()

        let listed = try #require(root.listedWorkspace(at: [worktree]))
        #expect(listed.store === web)
        #expect(PathKey.normalized(listed.workspace.path) == PathKey.normalized(worktree))
    }
}
