import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Rows and New workspace form of a folder of several repositories", .serialized)
struct GroupRowsTests {
    /// `ivroshe` without git holding `api`, `web`, `infra` and `docs` and a file of its own, opened.
    private func plainRoot() async throws -> (disk: DiskWorkspaces, root: ProjectStore) {
        let disk = try await DiskWorkspaces(
            repositories: ["ivroshe/api", "ivroshe/web", "ivroshe/infra", "ivroshe/docs"]
        )
        try disk.write("compose.yml", "services: {}\n", in: disk.repo("ivroshe"))
        let root = await disk.open(disk.repo("ivroshe"))
        return (disk, root)
    }

    private func request(_ disk: DiskWorkspaces, _ names: [String]) -> NewWorkspaceRequest {
        NewWorkspaceRequest(
            branchType: "feature",
            branchName: "refunds",
            agent: .shell,
            projects: names.map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
        )
    }

    @Test("A row shows two projects and counts the rest")
    func labels() {
        #expect(GroupRowProjects(["api"]).shown == ["api"])
        #expect(GroupRowProjects(["api"]).more == 0)
        let three = GroupRowProjects(["api", "web", "docs"])
        #expect(three.shown == ["api", "web"])
        #expect(three.more == 1)
    }

    @Test("The root's row counts its projects and says when any has uncommitted changes")
    func rootRow() async throws {
        let (disk, root) = try await plainRoot()
        #expect(root.multiRepoRootRow?.note == "4 projects")
        try disk.write("shared.txt", "one\ntwo\n", in: disk.repo("ivroshe/web"))
        let web = try #require(root.members.first { $0.project.name == "web" })
        await web.refreshGit()
        let row = try #require(root.multiRepoRootRow)
        #expect(row.note == "4 projects · uncommitted")
        #expect(row.additions + row.deletions > 0)
        let api = try #require(root.members.first { $0.project.name == "api" })
        #expect(api.multiRepoRootRow == nil)
    }

    @Test("A workspace's row names its projects; Add project offers the others from their main branch")
    func groupRowAndAddable() async throws {
        let (disk, root) = try await plainRoot()
        await root.creations.newWorkspace(request(disk, ["api", "web", "docs"]))
        let model = try #require(root.workspaces.first { $0.record.groupID != nil })
        let row = try #require(root.groups.groupRow(of: model))
        // In the folder's order.
        #expect(row.projects.shown == ["api", "docs"])
        #expect(row.projects.more == 1)
        #expect(row.names == ["api", "docs", "web"])
        let addable = root.groups.addableProjects(to: model)
        #expect(addable.map(\.name) == ["infra"])
        #expect(addable.first?.base == "main")

        await root.groups.addProjectFromMenu(disk.repo("ivroshe/infra"), to: model)
        guard case .done(let title, let detail) = root.notice else {
            Issue.record("expected a notice, got \(String(describing: root.notice))")
            return
        }
        #expect(title == "Added infra to \(model.name)")
        #expect(detail == "worktree on feature/refunds from main · no setup")
        #expect(root.groups.addableProjects(to: model).isEmpty)
        #expect(root.groups.groupRow(of: model)?.projects.more == 2)

        // A second Add of the same project tells why nothing happened.
        await root.groups.addProjectFromMenu(disk.repo("ivroshe/infra"), to: model)
        guard case .failure(let failed, _) = root.notice else {
            Issue.record("expected a failure notice")
            return
        }
        #expect(failed == "infra not added to \(model.name)")

        await root.groups.addProjectFromMenu(disk.repo("ivroshe/gone"), to: model)
        #expect(
            root.notice
                == .failureNamingProject(
                    title: "gone not added to \(model.name)",
                    detail: "gone is not a project of ivroshe.",
                    project: "ivroshe",
                    detailUnderProject: "gone is not a project of this folder."
                )
        )
    }

    @Test("The form checks nothing at first, then the checked projects with their bases")
    func form() async throws {
        let (disk, root) = try await plainRoot()
        var form = try #require(await root.groupWorkspaceForm())
        #expect(form.projects.map(\.name) == ["api", "docs", "infra", "web"])
        #expect(!form.canCreate)
        #expect(form.countNote == "0 of 4 · the agent edits only checked ones")

        form.toggle("api")
        form.toggle("web")
        form.setBase("develop", of: "web")
        #expect(form.canCreate)
        #expect(form.countNote == "2 of 4 · the agent edits only checked ones")
        #expect(form.chosen.map(\.name) == ["api", "web"])
        #expect(form.requestProjects.map(\.base) == ["main", "develop"])
        #expect(form.folder(named: "ws-1")?.lastPathComponent == "ws-1")

        form.toggle("api")
        form.toggle("web")
        #expect(!form.canCreate)
        withExtendedLifetime(disk) {}
    }

    @Test("The form says which checked projects leave uncommitted changes behind and which run no setup")
    func formNotes() throws {
        var form = GroupWorkspaceForm(
            root: "ivroshe",
            projects: [
                GroupFormProject(
                    name: "api",
                    path: URL(filePath: "/r/api"),
                    isRoot: false,
                    branch: "main",
                    hasSetup: true
                ),
                GroupFormProject(
                    name: "web",
                    path: URL(filePath: "/r/web"),
                    isRoot: false,
                    branch: "main",
                    uncommitted: 3
                ),
            ]
        )
        let api = form.projects[0]
        let web = form.projects[1]
        // An unchecked project says nothing of its setup.
        #expect(!form.lacksSetup(web))
        form.toggle("api")
        #expect(form.uncommittedNote == nil)
        #expect(!form.lacksSetup(api))
        form.toggle("web")
        #expect(form.uncommittedNote == "web has 3")
        #expect(form.lacksSetup(web))
    }

    @Test("The form reads each project's setup from its own Workspace settings")
    func formReadsSetups() async throws {
        let (disk, root) = try await plainRoot()
        let api = try #require(root.members.first { $0.project.name == "api" })
        #expect(
            api.settings.saveWorkspaceSettings(
                setup: "make up",
                teardown: nil,
                copy: [],
                shown: api.settings.snapshot()
            )
        )
        var form = try #require(await root.groupWorkspaceForm())
        form.toggle("api")
        form.toggle("web")
        let byName = Dictionary(uniqueKeysWithValues: form.projects.map { ($0.name, $0) })
        #expect(try !form.lacksSetup(#require(byName["api"])))
        #expect(try form.lacksSetup(#require(byName["web"])))
        withExtendedLifetime(disk) {}
    }

    @Test("A root that is a repository is always checked, runs no setup, and alone cannot make a workspace")
    func repositoryRootInForm() {
        var form = GroupWorkspaceForm(
            root: "shop",
            projects: [
                GroupFormProject(
                    name: "shop",
                    path: URL(filePath: "/r/shop"),
                    isRoot: true,
                    branch: "main",
                    hasSetup: true
                ),
                GroupFormProject(name: "web", path: URL(filePath: "/r/shop/web"), isRoot: false, branch: "main"),
            ]
        )
        #expect(form.isChecked(form.projects[0]))
        #expect(!form.canCreate)
        form.toggle("shop")
        #expect(form.isChecked(form.projects[0]))
        form.toggle("web")
        #expect(form.canCreate)
        #expect(form.chosen.map(\.name) == ["shop", "web"])
        // The root's setup is its window's and never runs for a workspace: its row says nothing of it.
        form.projects[0].hasSetup = false
        #expect(!form.lacksSetup(form.projects[0]))
        #expect(form.lacksSetup(form.projects[1]))
    }

    @Test("The branch must be free in every checked project")
    func branchProblem() async throws {
        let (disk, root) = try await plainRoot()
        try await disk.git("branch", "feature/refunds", in: disk.repo("ivroshe/web"))
        let roots = [disk.repo("ivroshe/api"), disk.repo("ivroshe/web")]
        let problem = await root.creations.groupBranchNameProblem(type: "feature", name: "refunds", in: roots)
        #expect(problem == .takenIn(branch: "feature/refunds", repository: "web"))
        #expect(await root.creations.groupBranchNameProblem(type: "feature", name: "refunds", in: [roots[0]]) == nil)
        #expect(await root.creations.freeBranchName(type: "feature", name: "refunds", in: roots) == "refunds-2")
    }
}
