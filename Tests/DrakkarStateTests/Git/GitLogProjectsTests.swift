import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Git log of a folder of several repositories", .hangGuard)
struct GitLogProjectsTests {
    /// A folder without git holding `api` and `web`, each with two commits on days that alternate:
    /// `api 1`, `web 1`, `api 2`, `web 2` from the oldest.
    private func openRoot() async throws -> (disk: DiskWorkspaces, project: ProjectStore) {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let days = [("api", "api 1", 1), ("web", "web 1", 2), ("api", "api 2", 3), ("web", "web 2", 4)]
        for (name, subject, day) in days {
            let folder = disk.repo("ivroshe/\(name)")
            try disk.write("\(name).txt", subject, in: folder)
            try await disk.git("add", "--all", in: folder)
            try await disk.git("commit", "--quiet", "-m", subject, "--date=2026-01-0\(day)T12:00:00Z", in: folder)
        }
        let project = await disk.open(disk.repo("ivroshe"))
        return (disk, project)
    }

    private func log(of disk: DiskWorkspaces, _ project: ProjectStore) -> GitLogStore {
        GitLogStore(project: project, services: GitScreenServices(details: disk.client, files: NoFiles()))
    }

    @Test("Commits of two repositories make one feed by date; the Project filter keeps one, whose graph has lines")
    func feedAndProjectFilter() async throws {
        let (disk, project) = try await openRoot()
        let log = log(of: disk, project)
        await log.reload()
        #expect(log.isMultiRepo)
        #expect(log.projects.map(\.name) == ["api", "web"])
        #expect(log.projects.map(\.prefix) == ["api/", "web/"])
        let dated = log.commits.filter { $0.subject != "initial" }
        #expect(dated.map(\.subject) == ["web 2", "api 2", "web 1", "api 1"])
        #expect(dated.map(\.project) == ["web", "api", "web", "api"])
        #expect(log.commits.count == 6)
        #expect(log.projectCounts == ["api": 3, "web": 3])
        // Lines between the commits of two repositories would say nothing: only dots.
        #expect(log.graph.isEmpty)

        log.filters.projects = ["api"]
        #expect(log.commits.map(\.subject) == ["api 2", "api 1", "initial"])
        #expect(log.commits.allSatisfy { $0.project == "api" })
        #expect(log.graph.count == 3)
        #expect(log.filters.isActive)

        log.filters.projects = ["api", "web"]
        #expect(log.commits.count == 6)
        #expect(log.graph.isEmpty)
        withExtendedLifetime(disk) {}
    }

    @Test("A branch picked in one project reads that project alone; picked for all, every project that has it")
    func branchOfProject() async throws {
        let (disk, project) = try await openRoot()
        try await disk.git("branch", "feature", "HEAD~1", in: disk.repo("ivroshe/web"))
        let log = log(of: disk, project)
        await log.reload()
        var filters = LogFilters()
        filters.branches = [LogBranch(ref: "main", project: "web")]
        log.filters = filters
        #expect(await eventually { log.commits.map(\.subject) == ["web 2", "web 1", "initial"] })
        filters.branches = [LogBranch(ref: "feature")]
        log.filters = filters
        #expect(await eventually { log.commits.map(\.subject) == ["web 1", "initial"] })
        #expect(log.commits.allSatisfy { $0.project == "web" })
        withExtendedLifetime(disk) {}
    }

    @Test("The files of a selected commit start with its project's folder, and its message is read in its repository")
    func selectedCommitOfProject() async throws {
        let (disk, project) = try await openRoot()
        let log = log(of: disk, project)
        await log.reload()
        let web = try #require(log.commits.first { $0.subject == "web 1" })
        log.select(web)
        #expect(log.selectedProject == "web")
        #expect(await eventually { log.selectedFiles.map(\.path) == ["web/web.txt"] })
        #expect(log.selected?.subject == "web 1")
        #expect(log.repositoryPath(of: "web/web.txt", in: web) == "web.txt")
        #expect(log.shownPath(of: "web.txt", in: web) == "web/web.txt")
        withExtendedLifetime(disk) {}
    }

    @Test("A root that is a repository itself is one of the projects, its files without a prefix")
    func repositoryRoot() async throws {
        let disk = try await DiskWorkspaces(repositories: ["shop", "shop/vendor"])
        let root = disk.repo("shop")
        try disk.write(".gitignore", "vendor/\n", in: root)
        try await disk.commitAll("Ignore vendor", in: root)
        let project = await disk.open(root)
        let log = log(of: disk, project)
        await log.reload()
        #expect(log.projects.map(\.name) == ["shop", "vendor"])
        #expect(log.projects.map(\.prefix) == ["", "vendor/"])
        let ignore = try #require(log.commits.first { $0.subject == "Ignore vendor" })
        #expect(ignore.project == "shop")
        log.select(ignore)
        #expect(await eventually { log.selectedFiles.map(\.path) == [".gitignore"] })
        withExtendedLifetime(disk) {}
    }

    @Test("Branches added from two projects each read their own project; one a project lacks is left out there")
    func branchesOfProjects() async throws {
        let (disk, project) = try await openRoot()
        try await disk.git("branch", "feature", "HEAD~1", in: disk.repo("ivroshe/web"))
        let log = log(of: disk, project)
        await log.reload()
        let expected = ["api 1", "api 2", "initial", "initial", "web 1"]
        var filters = LogFilters()
        filters.branches = [LogBranch(ref: "main", project: "api"), LogBranch(ref: "feature", project: "web")]
        log.filters = filters
        #expect(await eventually { log.commits.map(\.subject).sorted() == expected })
        filters.branches = [LogBranch(ref: "feature"), LogBranch(ref: "main", project: "api")]
        log.filters = filters
        #expect(await eventually { log.commits.map(\.subject).sorted() == expected })
        withExtendedLifetime(disk) {}
    }

    @Test("In one repository a filtered branch deleted outside the app leaves the others' commits showing")
    func branchDeletedOutside() async throws {
        let disk = try await DiskWorkspaces(repositories: ["shop"])
        let repo = disk.repo("shop")
        try await disk.git("branch", "kept", in: repo)
        try await disk.git("branch", "gone", in: repo)
        let log = log(of: disk, await disk.open(repo))
        await log.reload()
        log.filters.branches = [LogBranch(ref: "kept"), LogBranch(ref: "gone")]
        #expect(await eventually { !log.commits.isEmpty })
        try await disk.git("branch", "-D", "gone", in: repo)
        await log.reload()
        #expect(log.error == nil)
        #expect(!log.commits.isEmpty)
        withExtendedLifetime(disk) {}
    }

    @Test("The paths of each project are its own; a project with none of the chosen paths is left out")
    func filtersOfProject() {
        var filters = LogFilters()
        filters.paths = ["web/src/", "web/", "api/a.py", "README.md"]
        let nested = ["api/", "web/"]
        #expect(GitLogStore.filters(filters, of: "web", prefix: "web/", nested: nested)?.paths == ["src/", "."])
        #expect(GitLogStore.filters(filters, of: "api", prefix: "api/", nested: nested)?.paths == ["a.py"])
        #expect(GitLogStore.filters(filters, of: "ivroshe", prefix: "", nested: nested)?.paths == ["README.md"])
        filters.paths = ["web/src/"]
        #expect(GitLogStore.filters(filters, of: "api", prefix: "api/", nested: nested) == nil)
        filters.paths = []
        filters.branches = [LogBranch(ref: "main", project: "web")]
        #expect(GitLogStore.filters(filters, of: "api", prefix: "api/", nested: nested) == nil)
        #expect(GitLogStore.filters(filters, of: "web", prefix: "web/", nested: nested) == filters)
    }

    @Test("Merging keeps each repository's own order, newest first between them")
    func mergeKeepsOrder() {
        func commit(_ hash: String, day: Int, project: String) -> Commit {
            Commit(
                hash: hash,
                parents: [],
                author: "a",
                email: "",
                date: Date(timeIntervalSince1970: Double(day) * 86_400),
                subject: hash,
                project: project
            )
        }
        // A commit older than its child, as a rebase leaves it: the repository's order stands.
        let api = [commit("a3", day: 3, project: "api"), commit("a5", day: 5, project: "api")]
        let web = [commit("w4", day: 4, project: "web"), commit("w2", day: 2, project: "web")]
        #expect(GitLogStore.merged([api, web]).map(\.hash) == ["w4", "a3", "a5", "w2"])
        #expect(GitLogStore.merged([[], web]).map(\.hash) == ["w4", "w2"])
    }

    @Test("The reload signature follows the branch and the changes of every repository")
    func signatureFollowsMembers() async throws {
        let (disk, project) = try await openRoot()
        let log = log(of: disk, project)
        let before = log.gitSignature
        let web = try #require(project.members.last)
        try disk.write("web.txt", "changed\n", in: disk.repo("ivroshe/web"))
        await web.refreshGit()
        #expect(web.gitState.uncommittedCount == 1)
        #expect(log.gitSignature != before)
        withExtendedLifetime(disk) {}
    }
}
