import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Review and Commit of a folder of several repositories: its main checkout and its workspaces, each project
/// read and committed by its own git.
@MainActor
@Suite("Review and Commit of a folder of several repositories", .serialized)
struct MultiRepoReviewTests {
    /// `ivroshe` without git holding `projects`, opened.
    private func plainRoot(_ projects: [String]) async throws -> (disk: DiskWorkspaces, root: ProjectStore) {
        let disk = try await DiskWorkspaces(repositories: projects.map { "ivroshe/\($0)" })
        let root = await disk.open(disk.repo("ivroshe"))
        return (disk, root)
    }

    /// Makes the workspace `feature/login` of `names`, each from `bases[name]` or its main branch.
    private func workspace(
        _ disk: DiskWorkspaces,
        _ root: ProjectStore,
        _ names: [String],
        in folder: String = "ivroshe",
        bases: [String: String] = [:]
    ) async throws -> WorkspaceModel {
        await root.creations.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .shell,
                projects: names.map { GroupProject(projectRoot: disk.repo("\(folder)/\($0)"), base: bases[$0]) }
            )
        )
        #expect(root.creations.error == nil)
        for member in root.members { await member.refreshGit() }
        await root.refreshGit()
        return try #require(root.workspaces.first { $0.record.groupID != nil })
    }

    private func loaded(_ review: ReviewStore, files count: Int) async -> Bool {
        await eventually { !review.isLoading && review.files.count == count && !review.projects.isEmpty }
    }

    @Test("The same path in two projects is two files: each with its own diff, notes and project")
    func samePathInTwoProjects() async throws {
        let (disk, root) = try await plainRoot(["api", "web"])
        let model = try await workspace(disk, root, ["api", "web"])
        try disk.write("shared.txt", "api\n", in: model.path.appending(path: "api"))
        try disk.write("shared.txt", "web\n", in: model.path.appending(path: "web"))
        let review = disk.center.store(for: root)

        review.review(model)

        #expect(await loaded(review, files: 2))
        #expect(review.files.map(\.path) == ["api/shared.txt", "web/shared.txt"])
        #expect(review.files.map(\.projectPrefix) == ["api/", "web/"])
        #expect(review.showsProjects)
        #expect(review.treeProjects.map(\.name) == ["api", "web"])
        review.select("web/shared.txt")
        #expect(await eventually { review.selection?.file.path == "web/shared.txt" })
        let added = review.selection?.diff.hunks.flatMap(\.lines).filter { $0.kind == .added }.map(\.text)
        #expect(added == ["web"])
        review.notebook.addNote(path: "api/shared.txt", line: 1, onRemovedLine: false, code: "api", text: "Why api?")
        #expect(review.notebook.notes(inFile: "api/shared.txt").count == 1)
        #expect(review.notebook.notes(inFile: "web/shared.txt").isEmpty)
        let rows = ReviewTree.groupedRows(
            review.files,
            projects: review.treeProjects,
            openUnversioned: [""]
        )
        #expect(
            rows.map(\.key) == [
                ReviewTreeRow.projectKey + "api/", "api/shared.txt", ReviewTreeRow.projectKey + "web/",
                "web/shared.txt",
            ]
        )
    }

    @Test("Merge counts the projects with commits; before any, those with changes; before those, all")
    func finishCount() async throws {
        let (disk, root) = try await plainRoot(["api", "web", "docs"])
        let model = try await workspace(disk, root, ["api", "web", "docs"])
        let review = disk.center.store(for: root)
        review.review(model)
        #expect(await eventually { !review.isLoading && review.projects.count == 3 })
        #expect(review.groupFinishCount == 3)
        #expect(root.groups.groupRow(of: model)?.finishCount == 3)

        try disk.write("shared.txt", "api\n", in: model.path.appending(path: "api"))
        try disk.write("shared.txt", "web\n", in: model.path.appending(path: "web"))
        for member in root.members { await member.refreshGit() }
        review.review(model)
        #expect(await loaded(review, files: 2))
        #expect(review.groupFinishCount == 2)
        #expect(root.groups.groupRow(of: model)?.finishCount == 2)

        _ = try await disk.commitAll("Change api", in: model.path.appending(path: "api"))
        for member in root.members { await member.refreshGit() }
        review.review(model)
        #expect(await eventually { !review.isLoading && review.projectsWithCommits.count == 1 })
        #expect(review.groupFinishCount == 1)
        #expect(root.groups.groupRow(of: model)?.finishCount == 1)
    }

    @Test("Rollback and Add to git act on the file's own project")
    func actionsByProject() async throws {
        let (disk, root) = try await plainRoot(["api", "web"])
        let model = try await workspace(disk, root, ["api", "web"])
        let api = model.path.appending(path: "api")
        let web = model.path.appending(path: "web")
        try disk.write("shared.txt", "api\n", in: api)
        try disk.write("shared.txt", "web\n", in: web)
        try disk.write("new.txt", "new\n", in: web)
        let review = disk.center.store(for: root)
        review.review(model)
        #expect(await loaded(review, files: 3))

        await review.beginRollback(.file("web/shared.txt"))
        guard case .rollback(let facts) = review.dialog else {
            Issue.record("Rollback did not open")
            return
        }
        #expect(facts.checked == ["web/shared.txt"])
        #expect(facts.files.map(\.path) == ["api/shared.txt", "web/shared.txt"])
        await review.runRollback(["web/shared.txt"], deletingAdded: false)
        #expect(try String(contentsOf: web.appending(path: "shared.txt"), encoding: .utf8) == "one\n")
        #expect(try String(contentsOf: api.appending(path: "shared.txt"), encoding: .utf8) == "api\n")

        await review.addToGit(.projectUnversioned("web/"))
        let status = try await disk.git("status", "--porcelain", "new.txt", in: web)
        #expect(review.notice == nil)
        #expect(status == "A  new.txt")
    }

    @Test("A project with only new files is in UNVERSIONED alone; the main checkout lists changes behind folders")
    func projectWithoutChangesHidden() async throws {
        let (disk, root) = try await plainRoot(["api", "docs", "web"])
        let model = try await workspace(disk, root, ["api", "docs", "web"])
        try disk.write("shared.txt", "changed\n", in: model.path.appending(path: "api"))
        try disk.write("new.txt", "new\n", in: model.path.appending(path: "web"))
        let review = disk.center.store(for: root)

        review.review(model)

        #expect(await loaded(review, files: 2))
        #expect(review.treeProjects.map(\.name) == ["api", "docs", "web"])
        let rows = ReviewTree.groupedRows(review.files, projects: review.treeProjects, openUnversioned: [])
        let projects = rows.compactMap { row -> String? in
            if case .project(let project, _, _) = row { return project.name }
            return nil
        }
        #expect(projects == ["api"])
        // web has only a new file: it heads it in the UNVERSIONED group, which opens as a pick of the file does.
        #expect(rows.last == .unversioned(fileCount: 1))
        review.select("web/new.txt")
        #expect(await eventually { review.selection?.file.path == "web/new.txt" })
        #expect(review.changes?.openUnversioned == [""])
        #expect(review.changes?.shownFiles.map(\.path) == ["api/shared.txt", "web/new.txt"])
        let open = ReviewTree.groupedRows(review.files, projects: review.treeProjects, openUnversioned: [""])
        let web = try #require(review.treeProjects.first { $0.name == "web" })
        #expect(open.suffix(2).map(\.key) == [ReviewTreeRow.unversionedProjectKey("web/"), "web/new.txt"])
        #expect(open.contains(.unversionedProject(web)))
        #expect(ReviewScope.projectUnversioned("web/").files(in: review.files).map(\.path) == ["web/new.txt"])
        // Picked alone, web keeps its own group, as a copy of one does.
        review.pickProject("web/")
        let picked = ReviewTree.groupedRows(
            review.files,
            projects: review.treeProjects,
            openUnversioned: try #require(review.changes).openUnversioned
        )
        #expect(picked == [.unversioned(fileCount: 1, project: "web/")])
        review.pickProject(nil)
        #expect(ReviewScope.project("api/").files(in: review.files).map(\.path) == ["api/shared.txt"])

        try disk.write("shared.txt", "edited\n", in: disk.repo("ivroshe/docs"))
        await root.members.first { $0.project.name == "docs" }?.refreshGit()
        // Open in Review from the root's Files names the file from the root's folder.
        review.review(root.main, file: "docs/shared.txt")
        #expect(await loaded(review, files: 1))
        #expect(review.files.map(\.path) == ["docs/shared.txt"])
        #expect(review.comparison == .uncommitted)
        #expect(await eventually { review.selection?.file.path == "docs/shared.txt" })
    }

    @Test("Each project is compared with its own base, picked for its branch alone")
    func basePerProject() async throws {
        let (disk, root) = try await plainRoot(["api", "web"])
        let web = disk.repo("ivroshe/web")
        try await disk.git("switch", "--quiet", "-c", "develop", in: web)
        try disk.write("develop.txt", "develop\n", in: web)
        try await disk.commitAll("Develop", in: web)
        try await disk.git("switch", "--quiet", "main", in: web)
        try await disk.git("branch", "release", in: disk.repo("ivroshe/api"))
        for member in root.members { await member.refreshGit() }
        let model = try await workspace(disk, root, ["api", "web"], bases: ["web": "develop"])
        let api = model.path.appending(path: "api")
        try disk.write("shared.txt", "api\n", in: api)
        try await disk.commitAll("Change api", in: api)
        try disk.write("shared.txt", "web\n", in: model.path.appending(path: "web"))
        let review = disk.center.store(for: root)

        review.review(model)

        #expect(await loaded(review, files: 2))
        #expect(review.comparison == .sinceBase)
        #expect(review.slice(of: "api/")?.compareBase == "main")
        #expect(review.slice(of: "web/")?.compareBase == "develop")
        #expect(review.slice(of: "web/")?.foundBase == ReviewBase(name: "develop", source: .workspaceBase))
        #expect(review.treeProjects.map(\.base) == ["main", "develop"])
        // develop.txt is in web's base, so it is no change of the workspace.
        #expect(review.files.map(\.path) == ["api/shared.txt", "web/shared.txt"])
        #expect(review.slice(of: "api/")?.commitsAhead == 1)
        #expect(review.slice(of: "api/")?.facts.commits.map(\.subject) == ["Change api"])
        #expect(review.commitsAhead == 1)
        #expect(review.projectsAheadHint == "api: 1 ahead of main")

        review.pickBase("release", inProject: "api/")

        #expect(await eventually { !review.isLoading && review.slice(of: "api/")?.compareBase == "release" })
        #expect(review.slice(of: "web/")?.compareBase == "develop")
        #expect(review.treeProjects.map(\.base) == ["release", "develop"])
    }

    @Test("A project picked in the panel is shown alone: its files, base and commits; the chip counts all")
    func pickedProject() async throws {
        let (disk, root) = try await plainRoot(["api", "web"])
        let web = disk.repo("ivroshe/web")
        try await disk.git("switch", "--quiet", "-c", "develop", in: web)
        try await disk.git("switch", "--quiet", "main", in: web)
        try await disk.git("branch", "release", in: disk.repo("ivroshe/api"))
        for member in root.members { await member.refreshGit() }
        let model = try await workspace(disk, root, ["api", "web"], bases: ["web": "develop"])
        let api = model.path.appending(path: "api")
        try disk.write("shared.txt", "api\n", in: api)
        try await disk.commitAll("Change api", in: api)
        try disk.write("shared.txt", "web\nweb\n", in: model.path.appending(path: "web"))
        let review = disk.center.store(for: root)
        review.review(model)
        #expect(await loaded(review, files: 2))
        #expect(
            review.compareLabel
                == ReviewCompareLabel(
                    branch: "feature/login",
                    base: "base",
                    opensBaseList: false,
                    hint: "api vs main · web vs develop"
                )
        )
        #expect(review.projectChoices.map(\.name) == ["api", "web"])
        #expect(review.projectChoices.map(\.additions) == [1, 2])

        review.pickProject("web/")

        #expect(review.shownProject == "web/")
        #expect(review.files.map(\.path) == ["web/shared.txt"])
        #expect(review.changes?.allFiles.count == 2)
        #expect(review.targetGroups.additions == 3)
        #expect(review.groups.additions == 2)
        #expect(review.treeProjects.map(\.name) == ["web"])
        let rows = ReviewTree.groupedRows(review.files, projects: review.treeProjects, openUnversioned: [])
        #expect(rows.map(\.key) == ["web/shared.txt"])
        #expect(review.compareBase == "develop")
        let developLabel = ReviewCompareLabel(branch: "feature/login", base: "develop", opensBaseList: true)
        #expect(review.compareLabel == developLabel)
        #expect(review.commitsAhead == 0)

        review.pickProject("api/")
        #expect(review.commitsAhead == 1)
        #expect(review.foundBase?.name == "main")
        review.pickBase("release")
        #expect(await eventually { !review.isLoading && review.slice(of: "api/")?.compareBase == "release" })
        #expect(review.slice(of: "web/")?.compareBase == "develop")
        #expect(review.shownProject == "api/")

        // The pick stays with the workspace while another copy is shown.
        review.review(root.main)
        #expect(await eventually { !review.isLoading && review.target === root.main })
        #expect(review.shownProject == nil)
        review.review(model)
        #expect(await eventually { !review.isLoading && review.changes?.allFiles.count == 2 })
        #expect(review.shownProject == "api/")
        #expect(review.files.map(\.path) == ["api/shared.txt"])
        // A file of another project asked for shows with its project.
        review.select("web/shared.txt")
        #expect(review.shownProject == "web/")
        review.pickProject(nil)
        #expect(review.files.count == 2)
    }

    @Test("Projects of a workspace sharing their base name it in vs")
    func sharedBaseLabel() async throws {
        let (disk, root) = try await plainRoot(["api", "web"])
        let model = try await workspace(disk, root, ["api", "web"])
        try disk.write("shared.txt", "api\n", in: model.path.appending(path: "api"))
        try disk.write("shared.txt", "web\n", in: model.path.appending(path: "web"))
        let review = disk.center.store(for: root)
        review.review(model)
        #expect(await loaded(review, files: 2))
        #expect(review.compareLabel == ReviewCompareLabel(branch: "feature/login", base: "main", opensBaseList: false))
    }

    @Test("A project's picture renamed unchanged shows as pictures vs develop, not as text without changes")
    func renamedPictureInProject() async throws {
        let (disk, root) = try await plainRoot(["backend", "frontend"])
        let backendRoot = disk.repo("ivroshe/backend")
        let picture = "png\u{0}finished"
        try await disk.git("switch", "--quiet", "-c", "develop", in: backendRoot)
        try disk.write("public/email/game-finished.png", picture, in: backendRoot)
        try await disk.commitAll("Add the picture", in: backendRoot)
        for member in root.members { await member.refreshGit() }
        let model = try await workspace(disk, root, ["backend", "frontend"], bases: ["backend": "develop"])
        let backend = model.path.appending(path: "backend")
        try await disk.git("mv", "public/email/game-finished.png", "public/email/mini-app-finished.png", in: backend)
        let path = "backend/public/email/mini-app-finished.png"
        let review = disk.center.store(for: root)

        review.review(model)
        #expect(await loaded(review, files: 1))
        #expect(review.comparison == .sinceBase)
        review.select(path)

        #expect(await eventually { review.selection?.file.path == path })
        #expect(review.selection?.diff.unreadable == .binary)
        #expect(review.selection?.pictures?.before == .bytes(Data(picture.utf8)))
    }

    @Test("Diff with a project's branch shows the folder's Review of your branch on that project")
    func reviewAgainstProjectBranch() async throws {
        let (disk, root) = try await plainRoot(["api", "web"])
        let apiRoot = disk.repo("ivroshe/api")
        try await disk.git("branch", "staging", in: apiRoot)
        try disk.write("shared.txt", "api\n", in: apiRoot)
        try disk.write("shared.txt", "web\n", in: disk.repo("ivroshe/web"))
        for member in root.members { await member.refreshGit() }
        let api = try #require(root.members.first { $0.project.name == "api" })
        let review = disk.center.store(for: root)

        review.review(against: "staging", in: api)

        #expect(review.target === root.main)
        #expect(await eventually { !review.isLoading && review.slice(of: "api/")?.compareBase == "staging" })
        #expect(review.comparison == .sinceBase)
        #expect(review.shownProject == "api/")
        #expect(review.files.map(\.path) == ["api/shared.txt"])
        #expect(review.compareLabel?.base == "staging")
        #expect(review.compareLabel?.branch == "main")
    }

    @Test("Diff with in a folder holding one project compares that project with the branch")
    func reviewAgainstSoleProject() async throws {
        let (disk, root) = try await plainRoot(["api"])
        let apiRoot = disk.repo("ivroshe/api")
        try await disk.git("branch", "staging", in: apiRoot)
        try disk.write("shared.txt", "api\n", in: apiRoot)
        for member in root.members { await member.refreshGit() }
        let api = try #require(root.members.first { $0.project.name == "api" })
        let review = disk.center.store(for: root)

        review.review(against: "staging", in: api)

        #expect(await eventually { !review.isLoading && review.slice(of: "api/")?.compareBase == "staging" })
        #expect(review.comparison == .sinceBase)
        #expect(review.compareBase == "staging")
        #expect(review.shownProject == nil)
        #expect(review.files.map(\.path) == ["api/shared.txt"])
    }

    @Test("A project picked without a base shows its uncommitted changes; All projects goes back to vs")
    func pickedProjectWithoutBase() async throws {
        let (disk, root) = try await plainRoot(["api", "web"])
        let apiRoot = disk.repo("ivroshe/api")
        try await disk.git("branch", "staging", in: apiRoot)
        try disk.write("shared.txt", "api\n", in: apiRoot)
        try disk.write("shared.txt", "web\n", in: disk.repo("ivroshe/web"))
        for member in root.members { await member.refreshGit() }
        let api = try #require(root.members.first { $0.project.name == "api" })
        let review = disk.center.store(for: root)
        review.review(against: "staging", in: api)
        #expect(await eventually { !review.isLoading && review.slice(of: "api/")?.compareBase == "staging" })
        #expect(review.slice(of: "web/")?.compareBase == nil)

        review.pickProject("web/")

        #expect(review.comparison == .uncommitted)
        #expect(review.changes?.canCompareWithBase == false)
        #expect(review.compareLabel == nil)
        #expect(review.files.map(\.path) == ["web/shared.txt"])
        review.compare(.sinceBase)
        #expect(review.comparison == .uncommitted)

        review.pickProject(nil)

        #expect(review.comparison == .sinceBase)
        #expect(review.compareLabel?.base == "staging")
        #expect(review.files.count == 2)
    }

    @Test("Commit across projects: one message, a commit in each project with checked files")
    func commitInEachProject() async throws {
        let (disk, root) = try await plainRoot(["api", "docs", "web"])
        let model = try await workspace(disk, root, ["api", "docs", "web"])
        let api = model.path.appending(path: "api")
        let web = model.path.appending(path: "web")
        try disk.write("shared.txt", "api\n", in: api)
        try disk.write("shared.txt", "web\n", in: web)
        try disk.write("new.txt", "new\n", in: web)
        let store = CommitStore(
            project: root,
            copy: model,
            services: GitScreenServices(details: disk.client, files: DiskFiles(runner: SystemProcessRunner())),
            allFiles: false,
            message: "Change both"
        )

        await store.load()

        #expect(store.projects.map(\.name) == ["api", "docs", "web"])
        #expect(store.branch == "feature/login")
        #expect(store.changes.map(\.path) == ["api/shared.txt", "web/shared.txt"])
        #expect(store.unversioned.map(\.path) == ["web/new.txt"])
        #expect(store.checked == ["api/shared.txt", "web/shared.txt"])
        #expect(store.lastCommit == nil)
        store.toggle(["web/new.txt"])

        #expect(await store.commit())

        #expect(store.projectCommits.map(\.project) == ["api", "web"])
        #expect(store.projectCommits.map(\.files) == [1, 2])
        #expect(store.projectCommits.allSatisfy { $0.hash != nil })
        #expect(try await disk.git("log", "-1", "--format=%s", in: api) == "Change both")
        #expect(try await disk.git("log", "-1", "--format=%s", in: web) == "Change both")
        #expect(try await disk.git("status", "--porcelain", in: web).isEmpty)
        #expect(try await disk.git("log", "-1", "--format=%s", in: model.path.appending(path: "docs")) == "initial")
        // The projects' main checkouts keep their branches as they were.
        #expect(try await disk.git("log", "-1", "--format=%s", in: disk.repo("ivroshe/api")) == "initial")
    }

    @Test("In a root that is a repository, links to its files and the projects' folders are no changes")
    func rootLinksAreNoChanges() async throws {
        let disk = try await DiskWorkspaces(repositories: ["shop", "shop/api", "shop/web"])
        // The root ignores web; api is a folder it does not track.
        try disk.write(".gitignore", "web/\n.env\n", in: disk.repo("shop"))
        try await disk.git("add", ".gitignore", in: disk.repo("shop"))
        try await disk.git("commit", "--quiet", "-m", "Ignore web", in: disk.repo("shop"))
        try disk.write("notes.txt", "todo\n", in: disk.repo("shop"))
        try disk.write(".env", "TOKEN=1\n", in: disk.repo("shop"))
        let root = await disk.open(disk.repo("shop"))
        let model = try await workspace(disk, root, ["api"], in: "shop")
        // Its untracked file is its own work; what it ignores is linked.
        #expect(!disk.exists(model.path.appending(path: "notes.txt")))
        #expect(RootLink.isLink(".env", in: model.path, root: disk.repo("shop")))
        try disk.write("shared.txt", "api\n", in: model.path.appending(path: "api"))
        try disk.write("readme.md", "root\n", in: model.path)
        let review = disk.center.store(for: root)

        review.review(model)

        #expect(await loaded(review, files: 2))
        // The root's new file is under UNVERSIONED, after the changes of CHANGED FILES.
        #expect(review.files.map(\.path) == ["api/shared.txt", "readme.md"])
        #expect(review.files.map(\.projectPrefix) == ["api/", ""])
        #expect(review.treeProjects.map(\.name) == ["shop", "api"])

        let store = CommitStore(
            project: root,
            copy: model,
            services: GitScreenServices(details: disk.client, files: DiskFiles(runner: SystemProcessRunner())),
            allFiles: false,
            message: "Root and api"
        )
        await store.load()
        #expect(store.changes.map(\.path) == ["api/shared.txt"])
        #expect(store.unversioned.map(\.path) == ["readme.md"])
    }
}
