import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Merge of a workspace of several repositories whose projects were made from different branches: each goes
/// into its own base, checked out in its main checkout or nowhere.
@MainActor
@Suite("Finishing a workspace of several repositories into its bases", .serialized)
struct GroupFinishBaseTests {
    /// `ivroshe` without git holding `api` and `web`; the workspace `feature/login` has `api` made from
    /// `develop`, checked out nowhere, and `web` from `main`, checked out in its main checkout; a commit in each.
    private struct Setup {
        let disk: DiskWorkspaces
        let root: ProjectStore
        let model: WorkspaceModel
        let review: ReviewStore

        var api: URL { disk.repo("ivroshe/api") }
        var web: URL { disk.repo("ivroshe/web") }
    }

    private func setup() async throws -> Setup {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        try await disk.git("branch", "develop", in: disk.repo("ivroshe/api"))
        let root = await disk.open(disk.repo("ivroshe"))
        await root.creations.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .shell,
                projects: [
                    GroupProject(projectRoot: disk.repo("ivroshe/api"), base: "develop"),
                    GroupProject(projectRoot: disk.repo("ivroshe/web")),
                ]
            )
        )
        #expect(root.creations.error == nil)
        let model = try #require(root.workspaces.first { $0.record.groupID != nil })
        for name in ["api", "web"] {
            let folder = model.path.appending(path: name)
            try disk.write("\(name).txt", "\(name)\n", in: folder)
            _ = try await disk.commitAll("Change \(name)", in: folder)
        }
        await refresh(root)
        return Setup(disk: disk, root: root, model: model, review: disk.center.store(for: root))
    }

    private func refresh(_ root: ProjectStore) async {
        for member in root.members { await member.refreshGit() }
        await root.refreshGit()
    }

    private func facts(_ setup: Setup) async throws -> GroupMergeFacts {
        await setup.review.groupFinish.beginGroupMerge(setup.model)
        guard case .groupMerge(let facts) = setup.review.dialog else {
            Issue.record("Merge did not open: \(String(describing: setup.review.notice))")
            throw CancellationError()
        }
        return facts
    }

    /// Makes git refuse every merge commit in `repo`.
    private func refuseMerges(in repo: URL) throws {
        let hook = repo.appending(path: ".git/hooks/pre-merge-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: hook.path(percentEncoded: false)
        )
    }

    @Test("Each project goes into the branch it was made from: one checked out nowhere, one in its main checkout")
    func eachIntoItsBase() async throws {
        let setup = try await setup()
        let disk = setup.disk
        let apiMain = try await disk.git("rev-parse", "main", in: setup.api)

        let facts = try await facts(setup)
        #expect(facts.refusal == nil)
        #expect(facts.projects.map { "\($0.name) → \($0.into.branch)" } == ["api → develop", "web → main"])
        #expect(facts.projects.map(\.into.checkout) == [.nowhere, .inFolder])
        await setup.review.groupFinish.runGroupMerge(deleteAfter: false)

        #expect(try await disk.git("log", "-1", "--format=%s", "develop", in: setup.api).hasPrefix("Merge"))
        #expect(try await disk.git("show", "develop:api.txt", in: setup.api) == "api")
        #expect(try await disk.git("rev-parse", "main", in: setup.api) == apiMain)
        #expect(!disk.exists(setup.api.appending(path: "api.txt")))
        #expect(disk.exists(setup.web.appending(path: "web.txt")))
        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.succeeded)
        #expect(report.projects.map(\.line) == ["api → develop · 1 commit", "web → main · 1 commit"])
    }

    @Test("A failure in the second project moves the first's base back by its ref")
    func failureAfterNowherePutsBack() async throws {
        let setup = try await setup()
        let disk = setup.disk
        let developBefore = try await disk.git("rev-parse", "develop", in: setup.api)
        let webBefore = try await disk.git("rev-parse", "HEAD", in: setup.web)
        try refuseMerges(in: setup.web)

        _ = try await facts(setup)
        await setup.review.groupFinish.runGroupMerge(deleteAfter: false)

        #expect(try await disk.git("rev-parse", "develop", in: setup.api) == developBefore)
        #expect(try await disk.git("rev-parse", "HEAD", in: setup.web) == webBefore)
        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.projects.map(\.project) == ["api", "web"])
        #expect(report.projects.first?.state == .putBack)
    }

    @Test("A squash that fails in the second project moves the first's base, squashed without a folder, back")
    func squashFailureAfterNowherePutsBack() async throws {
        let setup = try await setup()
        let disk = setup.disk
        let developBefore = try await disk.git("rev-parse", "develop", in: setup.api)
        let webBefore = try await disk.git("rev-parse", "HEAD", in: setup.web)
        let hook = setup.web.appending(path: ".git/hooks/pre-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Records that api's squash commit, one parent on develop, was in when web's commit was refused.
        let check =
            "test \"$(git -C '\(setup.api.path(percentEncoded: false))' rev-parse develop^1)\" = \(developBefore) "
            + "&& test -z \"$(git -C '\(setup.api.path(percentEncoded: false))' rev-parse -q --verify develop^2)\" "
            + "&& touch '\(disk.base.path(percentEncoded: false))/api-squashed'"
        try "#!/bin/sh\nunset $(git rev-parse --local-env-vars)\n\(check)\nexit 1\n".write(
            to: hook,
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: hook.path(percentEncoded: false)
        )

        _ = try await facts(setup)
        await setup.review.groupFinish.runGroupMerge(.squash, deleteAfter: false)

        #expect(disk.exists(disk.base.appending(path: "api-squashed")))
        #expect(try await disk.git("rev-parse", "develop", in: setup.api) == developBefore)
        #expect(try await disk.git("rev-parse", "HEAD", in: setup.web) == webBefore)
        guard case .groupFinished(let report)? = setup.review.notice else {
            Issue.record("No notice: \(String(describing: setup.review.notice))")
            return
        }
        #expect(report.projects.map(\.project) == ["api", "web"])
        #expect(report.projects.first?.state == .putBack)
    }

    @Test("A base checked out in another folder refuses the merge, naming the project and the folder")
    func baseElsewhereRefuses() async throws {
        let setup = try await setup()
        let disk = setup.disk
        let other = disk.base.appending(path: "api-develop", directoryHint: .isDirectory)
        try await disk.git("worktree", "add", "--quiet", other.path(percentEncoded: false), "develop", in: setup.api)
        await refresh(setup.root)

        let facts = try await facts(setup)

        let refusal = try #require(facts.refusal)
        #expect(refusal.hasPrefix("api: develop is checked out in "))
        #expect(refusal.contains("api-develop"))
    }
}
