import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Push of a workspace of several repositories made without a name: its `ws-N` branch takes
/// the name in every project before anything is pushed, all or none.
@MainActor
@Suite("Naming the branch of a workspace of several repositories at its first push", .serialized)
struct GroupPushTests {
    /// `ivroshe` without git holding `api` and `web`, with a workspace of both on its `ws-N` branch, a commit in
    /// each project.
    private struct Setup {
        let disk: DiskWorkspaces
        let root: ProjectStore
        let model: WorkspaceModel
        let review: ReviewStore
        /// The branch the workspace was made on: `ws-1`.
        let unnamed: String

        func worktree(_ name: String) -> URL { model.path.appending(path: name) }

        func branch(of name: String) async throws -> String {
            try await disk.git("branch", "--show-current", in: worktree(name))
        }

        /// Gives the project `name` an origin, a bare repository, and returns it.
        @discardableResult
        func addOrigin(to name: String) async throws -> URL {
            let remote = disk.base.appending(path: "\(name).git", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
            try await disk.git("init", "--quiet", "--bare", "--initial-branch=main", in: remote)
            try await disk.git(
                "remote",
                "add",
                "origin",
                remote.path(percentEncoded: false),
                in: disk.repo("ivroshe/\(name)")
            )
            return remote
        }
    }

    private func setup() async throws -> Setup {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let root = await disk.open(disk.repo("ivroshe"))
        await root.creations.newWorkspace(
            NewWorkspaceRequest(
                agent: .shell,
                projects: ["api", "web"].map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
            )
        )
        #expect(root.creations.error == nil)
        let model = try #require(root.workspaces.first { $0.record.groupID != nil })
        let unnamed = try #require(model.branch)
        #expect(ReviewFinish.isUnnamed(unnamed))
        for name in ["api", "web"] {
            let folder = model.path.appending(path: name)
            try disk.write("shared.txt", "\(name)\n", in: folder)
            _ = try await disk.commitAll("Change \(name)", in: folder)
        }
        for member in root.members { await member.refreshGit() }
        await root.refreshGit()
        return Setup(disk: disk, root: root, model: model, review: disk.center.store(for: root), unnamed: unnamed)
    }

    @Test("Push of a ws-N branch renames it in every project, then pushes each under the new name")
    func pushRenamesEveryProject() async throws {
        let setup = try await setup()
        let remotes = [try await setup.addOrigin(to: "api"), try await setup.addOrigin(to: "web")]
        let proposal = try #require(await setup.review.groupFinish.groupBranchProposal(of: setup.model))
        #expect(proposal.current == setup.unnamed)

        #expect(await setup.review.finish.renameAndPush(setup.model, type: "feature", name: "login"))

        #expect(try await setup.branch(of: "api") == "feature/login")
        #expect(try await setup.branch(of: "web") == "feature/login")
        #expect(setup.disk.app.workspaceGroups.all.first?.branch == "feature/login")
        #expect(setup.model.branch == "feature/login")
        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.succeeded)
        for remote in remotes {
            #expect(try await setup.disk.git("branch", "--list", "feature/login", in: remote).contains("feature/login"))
        }
        // On origin now: the name is kept, nothing is offered again.
        #expect(await setup.review.groupFinish.groupBranchProposal(of: setup.model) == nil)
    }

    @Test("A project whose branch tracks origin's other branch is not pushed into it; the others still go")
    func chosenUpstreamNotPushedInto() async throws {
        let setup = try await setup()
        let api = try await setup.addOrigin(to: "api")
        let web = try await setup.addOrigin(to: "web")
        let repo = setup.disk.repo("ivroshe/api")
        try await setup.disk.git("push", "--quiet", "origin", "main:refs/heads/release", in: repo)
        try await setup.disk.git("fetch", "--quiet", "origin", in: repo)
        let release = try await setup.disk.git("rev-parse", "origin/release", in: repo)
        try await setup.disk.git("branch", "--quiet", "--set-upstream-to=origin/release", in: setup.worktree("api"))

        #expect(await setup.review.groupFinish.pushGroup(setup.model))

        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        let refusal =
            "\(setup.unnamed) tracks origin/release, and git pushes it to origin/\(setup.unnamed). "
            + "Push it with Push…, which shows where it goes."
        #expect(report.projects.map(\.state) == [.failed(refusal), .pushed(remoteBranch: setup.unnamed)])
        #expect(try await setup.disk.git("rev-parse", "release", in: api) == release)
        #expect(try await setup.disk.git("branch", "--list", setup.unnamed, in: api).isEmpty)
        #expect(try await setup.disk.git("branch", "--list", setup.unnamed, in: web).contains(setup.unnamed))
    }

    @Test("A name taken in one project is refused before any project is renamed, naming the project")
    func takenNameRenamesNone() async throws {
        let setup = try await setup()
        let remote = try await setup.addOrigin(to: "api")
        try await setup.addOrigin(to: "web")
        try await setup.disk.git("branch", "feature/login", in: setup.disk.repo("ivroshe/web"))

        let check = await setup.review.finish.checkBranchName("feature/login", for: setup.model)
        #expect(check == .takenLocally(suggestion: "feature/login-2", project: "web"))
        #expect(!(await setup.review.finish.renameAndPush(setup.model, type: "feature", name: "login")))

        #expect(
            setup.review.notice
                == .failure(title: "Not pushed", detail: "A local branch feature/login exists already in web.")
        )
        #expect(try await setup.branch(of: "api") == setup.unnamed)
        #expect(try await setup.branch(of: "web") == setup.unnamed)
        #expect(setup.disk.app.workspaceGroups.all.first?.branch == setup.unnamed)
        #expect(try await setup.disk.git("branch", "--list", in: remote).isEmpty)
    }
}
