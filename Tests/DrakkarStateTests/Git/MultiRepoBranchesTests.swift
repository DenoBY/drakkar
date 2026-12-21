import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Branches of a folder of several repositories", .serialized)
struct MultiRepoBranchesTests {
    @Test("The branch button names the branch most projects are on and how many others; its hint names who is off")
    func branchSummary() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web", "ivroshe/infra"])
        let project = await disk.open(disk.repo("ivroshe"))
        #expect(project.branchSummary == "main")
        #expect(project.branchSummaryHint == "Every project is on main")
        #expect(project.repositoryName == nil)
        #expect(project.members.map(\.repositoryName) == ["api", "infra", "web"])
        try await disk.git("switch", "--quiet", "-c", "legacy-ui", in: disk.repo("ivroshe/web"))
        let web = try #require(project.members.last)
        await web.refreshGit()
        #expect(project.branchSummary == "main +1")
        #expect(project.branchSummaryHint == "web is on legacy-ui")
    }

    @Test("The hint names the projects off the branch most are on, the first branch of a tie")
    func branchHint() {
        #expect(ProjectStore.branchHint([]) == nil)
        #expect(
            ProjectStore.branchHint([("api", "dev"), ("web", "main"), ("docs", "main")]) == "api is on dev"
        )
        #expect(ProjectStore.branchHint([("api", "dev"), ("web", "main")]) == "web is on main")
    }

    @Test("The summary is the branch most are on, the first of a tie, and how many others")
    func branchSummaryOfBranches() {
        #expect(ProjectStore.branchSummary([]) == nil)
        #expect(ProjectStore.branchSummary(["main", "main"]) == "main")
        #expect(ProjectStore.branchSummary(["master", "dev", "x", "x", "main", "x"]) == "x +3")
        #expect(ProjectStore.branchSummary(["dev", "main"]) == "dev +1")
    }

    @Test("New branch in all projects starts from what every project has and makes the branch in each")
    func newBranchInAll() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let api = disk.repo("ivroshe/api")
        let web = disk.repo("ivroshe/web")
        try await disk.git("branch", "shared-base", in: api)
        try await disk.git("branch", "api-only", in: api)
        try await disk.git("branch", "shared-base", in: web)
        let project = await disk.open(disk.repo("ivroshe"))

        let store = NewBranchStore(allProjectsOf: project)
        #expect(store.projects.map(\.repositoryName) == ["api", "web"])
        await store.load()
        #expect(store.bases.map(\.name) == ["main", "shared-base"])
        #expect(store.bases.first?.kind == .current)
        store.name = "api-only"
        #expect(store.check.tone == .error)
        #expect(store.check.message == "A branch named api-only exists already in api.")
        store.name = "feature/x"
        #expect(store.check.message == BranchNameCheck.plainBranches)

        let report = await store.create()

        #expect(report?.title == "Created branch feature/x in 2 of 2 projects")
        #expect(try await disk.git("branch", "--show-current", in: api) == "feature/x")
        #expect(try await disk.git("branch", "--show-current", in: web) == "feature/x")
        #expect(project.branchSummary == "feature/x")
    }

    @Test("A branch a worktree of one project holds is held in that project only")
    func holdersByProject() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let elsewhere = disk.base.appending(path: "api-ws", directoryHint: .isDirectory)
        try await disk.git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            "ws-branch",
            elsewhere.path(percentEncoded: false),
            in: disk.repo("ivroshe/api")
        )
        let project = await disk.open(disk.repo("ivroshe"))
        let api = try #require(project.members.first)
        let web = try #require(project.members.last)
        #expect(api.branchHolders["ws-branch"] != nil)
        #expect(web.branchHolders["ws-branch"] == nil)
        #expect(project.branchHolders.isEmpty)
    }
}
