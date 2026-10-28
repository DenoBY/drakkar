import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Folder of several repositories")
struct MultiRepoRootTests {
    @Test("A folder without git holding three repositories is one project of three, each read by a hidden member")
    func plainFolderOfThree() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/web", "ivroshe/api", "ivroshe/infra"])
        let root = disk.repo("ivroshe")
        try disk.write("README.md", "x\n", in: root)
        let project = await disk.open(root)
        let state = project.repository
        #expect(state.projects.map(\.name) == ["api", "infra", "web"])
        #expect(state.projects.allSatisfy { !$0.isRoot })
        #expect(state.rootHasCommits == nil)
        #expect(state.hasRepositories)
        #expect(!state.isGit)
        #expect(project.members.map(\.project.name) == ["api", "infra", "web"])
        #expect(project.members.allSatisfy { $0.repository == .git(hasCommits: true) && $0.owner === project })
        #expect(project.members.map(\.main.branch) == ["main", "main", "main"])
        #expect(project.branchSummary == "main")
        #expect(disk.app.projects.count == 1)
        #expect(disk.app.allStores.count == 4)
        #expect(disk.app.project(at: disk.repo("ivroshe/api")) == nil)
        #expect(disk.app.stores(at: disk.repo("ivroshe/api")).first === project.members.first)
        try await disk.git("switch", "--quiet", "-c", "feature", in: disk.repo("ivroshe/web"))
        await project.members[2].refreshGit()
        #expect(project.branchSummary == "2 branches")
        disk.app.closeProject(project)
        #expect(project.members.isEmpty)
    }

    @Test("A repository holding one that its .gitignore leaves out is a project of two, the root first")
    func repositoryWithIgnoredRepository() async throws {
        let disk = try await DiskWorkspaces(repositories: ["shop", "shop/vendor"])
        let root = disk.repo("shop")
        try disk.write(".gitignore", "vendor/\n", in: root)
        try await disk.commitAll("Ignore vendor", in: root)
        let project = await disk.open(root)
        let state = project.repository
        #expect(state.projects.map(\.name) == ["shop", "vendor"])
        #expect(state.projects.map(\.isRoot) == [true, false])
        #expect(state.rootHasCommits == true)
        #expect(state.isGit)
        #expect(project.mainName == "main")
        #expect(project.members.map(\.project.name) == ["vendor"])
        #expect(project.members.first?.repository == .git(hasCommits: true))
    }

    @Test("A submodule is not a project: its repository stays a project of one")
    func submoduleIsNoProject() async throws {
        let disk = try await DiskWorkspaces(repositories: ["app", "lib"])
        let root = disk.repo("app")
        try await disk.git(
            "-c",
            "protocol.file.allow=always",
            "submodule",
            "add",
            "--quiet",
            disk.repo("lib").path(percentEncoded: false),
            "lib",
            in: root
        )
        try await disk.commitAll("Add lib", in: root)
        let project = await disk.open(root)
        #expect(project.repository == .git(hasCommits: true))
        #expect(project.members.isEmpty)
    }

    @Test("A plain folder without repositories stays a plain folder")
    func plainFolderStaysPlain() async throws {
        let disk = try await DiskWorkspaces(repositories: [])
        let folder = disk.repo("notes")
        try disk.write("todo.md", "x\n", in: folder)
        let project = await disk.open(folder)
        #expect(project.repository == .plainFolder)
        #expect(!project.repository.hasRepositories)
        #expect(project.members.isEmpty)
        #expect(disk.app.allStores.count == 1)
    }

    @Test(
        "A repository that appears on the first level becomes a project, one that goes leaves; events go to their member"
    )
    func projectsFollowTheDisk() async throws {
        let watcher = FeedableWatcher()
        let disk = try await DiskWorkspaces(repositories: [], fileWatcher: watcher)
        let root = disk.repo("ivroshe")
        try disk.write("README.md", "x\n", in: root)
        let project = await disk.open(root)
        #expect(project.repository == .plainFolder)
        let api = disk.repo("ivroshe/api")
        try await disk.git("init", "--quiet", "--initial-branch=main", api.path(percentEncoded: false), in: root)
        try disk.write("a.txt", "a\n", in: api)
        try await disk.commitAll("initial", in: api)
        let rootPath = project.project.root.path(percentEncoded: false)
        #expect(await eventually { watcher.watched.contains(rootPath) })
        watcher.send(
            [FileEvent(path: api.path(percentEncoded: false), flags: [.created, .isDirectory])],
            under: project.project.root
        )
        #expect(await eventually { project.members.count == 1 })
        #expect(project.repository.projects.map(\.name) == ["api"])
        let member = try #require(project.members.first)
        #expect(await eventually { member.repository == .git(hasCommits: true) })
        try disk.write("a.txt", "changed\n", in: api)
        let file = api.appending(path: "a.txt").path(percentEncoded: false)
        watcher.send([FileEvent(path: file, flags: .modified)], under: project.project.root)
        #expect(await eventually { member.uncommittedCount == 1 })
        try FileManager.default.removeItem(at: api)
        watcher.send(
            [FileEvent(path: api.path(percentEncoded: false), flags: [.removed, .isDirectory])],
            under: project.project.root
        )
        #expect(await eventually { project.repository == .plainFolder })
        #expect(project.members.isEmpty)
    }
}
