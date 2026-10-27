import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Merge of a workspace into the branch it was made from, on real repositories: in the main checkout when it
/// is checked out there, without a folder when it is checked out nowhere, refused when another folder has it.
@Suite("Merge into the workspace's base", .serialized)
@MainActor
struct ReviewFinishIntoBaseTests {
    /// A repository on `main` with `develop` and a workspace made from `develop` holding one commit.
    private struct Setup {
        let disk: DiskWorkspaces
        let repo: URL
        let project: ProjectStore
        let workspace: WorkspaceModel
        let review: ReviewStore
    }

    private func setup(base: String = "develop") async throws -> Setup {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try await disk.git("branch", "develop", in: repo)
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "login", base: base)
        try disk.write("login.txt", "login\n", in: workspace.path)
        try await disk.commitAll("Login form", in: workspace.path)
        await project.refreshGit()
        return Setup(
            disk: disk,
            repo: repo,
            project: project,
            workspace: workspace,
            review: disk.center.store(for: project)
        )
    }

    private func mergeDialog(_ review: ReviewStore) throws -> MergeFacts {
        guard case .merge(let facts) = review.dialog else {
            Issue.record("Merge did not open: \(String(describing: review.notice))")
            throw CancellationError()
        }
        return facts
    }

    @Test("A base checked out in the main checkout merges there, as before")
    func baseInMainCheckout() async throws {
        let setup = try await setup()
        let disk = setup.disk
        try await disk.git("switch", "--quiet", "develop", in: setup.repo)
        await setup.project.refreshGit()

        let target = setup.review.mergeTarget(of: setup.workspace)
        #expect(target == MergeTarget(branch: "develop", folder: setup.project.project.root, isParent: false))
        await setup.review.beginMerge(setup.workspace)
        #expect(try mergeDialog(setup.review).target == "develop")
        await setup.review.runMerge(.mergeCommit, deleteAfter: false)

        #expect(try await disk.git("log", "-1", "--format=%s", in: setup.repo).hasPrefix("Merge"))
        #expect(disk.exists(setup.repo.appending(path: "login.txt")))
        #expect(try await disk.git("log", "-1", "--format=%s", "main", in: setup.repo) == "initial")
    }

    @Test("A base checked out nowhere takes a merge commit without a folder; the main checkout stays on main")
    func baseNowhereMergeCommit() async throws {
        let setup = try await setup()
        let disk = setup.disk
        let previous = try await disk.git("rev-parse", "develop", in: setup.repo)
        let branchTip = try await disk.git("rev-parse", "feature/login", in: setup.repo)
        try disk.write("shared.txt", "uncommitted\n", in: setup.repo)

        let target = setup.review.mergeTarget(of: setup.workspace)
        #expect(target.branch == "develop")
        #expect(target.checkout == .nowhere)
        #expect(setup.review.baseBranch(of: setup.workspace) == "develop")
        #expect(setup.workspace.commitsAhead == 1)
        await setup.review.beginMerge(setup.workspace)
        let facts = try mergeDialog(setup.review)
        #expect(facts.target == "develop")
        #expect(facts.refusal == nil)
        #expect(facts.uncommittedInTarget == 0)
        #expect(facts.into.rebaseRefusal != nil)
        await setup.review.runMerge(.mergeCommit, deleteAfter: false)

        let parents = try await disk.git("log", "-1", "--format=%P", "develop", in: setup.repo)
        #expect(parents == "\(previous) \(branchTip)")
        #expect(try await disk.git("show", "develop:login.txt", in: setup.repo) == "login")
        #expect(try await disk.git("branch", "--show-current", in: setup.repo) == "main")
        #expect(try await disk.git("log", "-1", "--format=%s", "main", in: setup.repo) == "initial")
        #expect(!disk.exists(setup.repo.appending(path: "login.txt")))
        #expect(try String(contentsOf: setup.repo.appending(path: "shared.txt"), encoding: .utf8) == "uncommitted\n")
        #expect(try await disk.git("stash", "list", in: setup.repo).isEmpty)
        #expect(
            setup.review.notice
                == .merged(
                    name: setup.workspace.name,
                    target: "develop",
                    commits: 1,
                    files: 1,
                    workspaceDeleted: false,
                    stash: nil
                )
        )
        #expect(setup.workspace.isMerged)
    }

    @Test("A base checked out nowhere takes a squash as one commit on its tip")
    func baseNowhereSquash() async throws {
        let setup = try await setup()
        let disk = setup.disk
        let previous = try await disk.git("rev-parse", "develop", in: setup.repo)

        await setup.review.beginMerge(setup.workspace)
        setup.review.squashMessage = "Login in one"
        await setup.review.runMerge(.squash, deleteAfter: false)

        #expect(try await disk.git("log", "-1", "--format=%P", "develop", in: setup.repo) == previous)
        #expect(try await disk.git("log", "-1", "--format=%s", "develop", in: setup.repo) == "Login in one")
        #expect(try await disk.git("show", "develop:login.txt", in: setup.repo) == "login")
        #expect(try await disk.git("branch", "--show-current", in: setup.repo) == "main")
    }

    @Test("Rebase into a base checked out nowhere is refused with the reason; nothing moves")
    func baseNowhereRebaseRefused() async throws {
        let setup = try await setup()
        let disk = setup.disk
        let previous = try await disk.git("rev-parse", "develop", in: setup.repo)
        let tip = try await disk.git("rev-parse", "feature/login", in: setup.repo)

        await setup.review.beginMerge(setup.workspace)
        await setup.review.runMerge(.rebase, deleteAfter: false)

        let reason = MergeTarget.rebaseRefusal(into: "develop")
        #expect(setup.review.notice == .failure(title: "Nothing merged", detail: reason))
        #expect(try await disk.git("rev-parse", "develop", in: setup.repo) == previous)
        #expect(try await disk.git("rev-parse", "feature/login", in: setup.repo) == tip)
    }

    @Test("An agent's merge_workspace merges into a base checked out nowhere too")
    func agentMergesIntoBase() async throws {
        let setup = try await setup()
        let disk = setup.disk

        let report = await setup.review.mergeForAgent(setup.workspace, deleteAfter: false, title: nil, caller: "pane")

        #expect(report.outcome == .merged(commits: 1, files: 1))
        #expect(report.target == "develop")
        #expect(try await disk.git("show", "develop:login.txt", in: setup.repo) == "login")
        #expect(try await disk.git("log", "-1", "--format=%s", "main", in: setup.repo) == "initial")
    }

    @Test("A base checked out in another workspace refuses the merge and names it")
    func baseInAnotherWorkspace() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let holder = try await disk.newWorkspace(in: project, type: "feature", name: "holder")
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "login", base: "feature/holder")
        try disk.write("login.txt", "login\n", in: workspace.path)
        try await disk.commitAll("Login form", in: workspace.path)
        await project.refreshGit()
        let review = disk.center.store(for: project)
        let previous = try await disk.git("rev-parse", "feature/holder", in: repo)

        let target = review.mergeTarget(of: workspace)
        #expect(target.checkout == .elsewhere(holder.name))
        await review.beginMerge(workspace)
        let refusal = MergeRefusal.checkedOutElsewhere(branch: "feature/holder", place: holder.name)
        #expect(try mergeDialog(review).refusal == refusal)
        #expect(refusal.reason == "feature/holder is checked out in \(holder.name)")
        review.closeDialog()

        let report = await review.mergeForAgent(workspace, deleteAfter: false, title: nil, caller: "pane")
        #expect(report.outcome == .refused(refusal.reason))
        #expect(try await disk.git("rev-parse", "feature/holder", in: repo) == previous)
        #expect(!disk.exists(holder.path.appending(path: "login.txt")))
    }

    @Test("A base that is no local branch merges into the main checkout's branch")
    func remoteBaseGoesToMain() async throws {
        let setup = try await setup(base: "main~0")
        let target = setup.review.mergeTarget(of: setup.workspace)
        #expect(target == MergeTarget(branch: "main", folder: setup.project.project.root, isParent: false))
    }
}
