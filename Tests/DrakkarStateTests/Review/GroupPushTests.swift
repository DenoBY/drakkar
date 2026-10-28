import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Push and pull requests of a workspace of several repositories made without a name: its `ws-N` branch takes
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
        await root.newWorkspace(
            NewWorkspaceRequest(
                agent: .shell,
                projects: ["api", "web"].map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
            )
        )
        #expect(root.workspaceError == nil)
        let model = try #require(root.workspaces.first { $0.groupID != nil })
        let unnamed = try #require(model.branch)
        #expect(ReviewStore.isUnnamed(unnamed))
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
        let proposal = try #require(await setup.review.groupBranchProposal(of: setup.model))
        #expect(proposal.current == setup.unnamed)

        #expect(await setup.review.renameAndPush(setup.model, type: "feature", name: "login"))

        #expect(try await setup.branch(of: "api") == "feature/login")
        #expect(try await setup.branch(of: "web") == "feature/login")
        #expect(setup.disk.app.workspaceGroups.first?.branch == "feature/login")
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
        #expect(await setup.review.groupBranchProposal(of: setup.model) == nil)
    }

    @Test("A name taken in one project is refused before any project is renamed, naming the project")
    func takenNameRenamesNone() async throws {
        let setup = try await setup()
        let remote = try await setup.addOrigin(to: "api")
        try await setup.addOrigin(to: "web")
        try await setup.disk.git("branch", "feature/login", in: setup.disk.repo("ivroshe/web"))

        let check = await setup.review.checkBranchName("feature/login", for: setup.model)
        #expect(check == .takenLocally(suggestion: "feature/login-2", project: "web"))
        #expect(!(await setup.review.renameAndPush(setup.model, type: "feature", name: "login")))

        #expect(
            setup.review.notice
                == .failure(title: "Not pushed", detail: "A local branch feature/login exists already in web.")
        )
        #expect(try await setup.branch(of: "api") == setup.unnamed)
        #expect(try await setup.branch(of: "web") == setup.unnamed)
        #expect(setup.disk.app.workspaceGroups.first?.branch == setup.unnamed)
        #expect(try await setup.disk.git("branch", "--list", in: remote).isEmpty)
    }

    @Test("Create pull requests names a ws-N branch first; Retry links its new pull request into the earlier one")
    func pullRequestsRenameAndRetryLinks() async throws {
        let setup = try await setup()
        let review = setup.review
        try await setup.addOrigin(to: "api")

        await review.beginGroupPullRequests(setup.model)
        guard case .groupPullRequest(let facts) = review.dialog else {
            Issue.record("Create pull requests did not open: \(String(describing: review.notice))")
            return
        }
        #expect(facts.proposal?.current == setup.unnamed)
        await review.createGroupPullRequests(title: "Login", body: "Both", isDraft: false, branch: "feature/login")

        #expect(try await setup.branch(of: "api") == "feature/login")
        #expect(try await setup.branch(of: "web") == "feature/login")
        guard case .groupFinished(let report)? = review.notice else {
            Issue.record("No notice: \(String(describing: review.notice))")
            return
        }
        #expect(report.retry == .pullRequests(prefixes: ["web/"], title: "Login", body: "Both"))
        #expect(setup.disk.pullRequestEdits.all.withLock(\.self).isEmpty)

        try await setup.addOrigin(to: "web")
        // The user edits api's description on GitHub meanwhile: Retry sets only its line of links.
        #expect(setup.disk.pullRequestEdits.bodies.withLock { $0["api"] } == "Both")
        setup.disk.pullRequestEdits.bodies.withLock { $0["api"] = "Both, by hand\r\n\r\n- [x] tested\r\n" }
        review.noticeShown()
        await review.retryGroupPullRequests(setup.model, prefixes: ["web/"], title: "Login", body: "Both")

        let url = "https://github.com/o/r/pull/7"
        let edits = setup.disk.pullRequestEdits.all.withLock(\.self)
        let byProject = Dictionary(
            edits.map { (PathKey.normalized($0.repository), $0.body) },
            uniquingKeysWith: { _, last in last }
        )
        #expect(byProject[PathKey.normalized(setup.worktree("web"))] == "Both\n\nGoes with api#7: \(url)")
        let api = byProject[PathKey.normalized(setup.worktree("api"))]
        #expect(api == "Both, by hand\r\n\r\n- [x] tested\n\nGoes with web#7: \(url)")
    }

    @Test("The line of links replaces the last one where it stands and keeps the rest of the description")
    func linkLine() {
        let line = "Goes with web#8: https://github.com/o/r/pull/8"
        #expect(PullRequestLinks.linking("", line: line) == line)
        #expect(PullRequestLinks.linking("Both\n\n", line: line) == "Both\n\n" + line)
        #expect(
            PullRequestLinks.linking("Both\r\n\r\nGoes with web#7: x\r\n\r\nThanks", line: line)
                == "Both\r\n\r\n\(line)\r\n\r\nThanks"
        )
        #expect(PullRequestLinks.linking("Both\n\nGoes with web#7: x", line: line) == "Both\n\n" + line)
    }
}
