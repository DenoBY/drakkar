import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The base of the "vs" switch found on a real repository by the real git client.
@Suite("Review base on disk", .serialized)
@MainActor
struct ReviewBaseOnDiskTests {
    @Test("Your branch in a repository whose origin was added by hand, without origin/HEAD, compares with main")
    func mainWithoutRemoteHead() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let remote = disk.base.appending(path: "remote.git", directoryHint: .isDirectory)
        try await disk.git("init", "--quiet", "--bare", "--initial-branch=main", remote.path(), in: disk.base)
        try await disk.git("remote", "add", "origin", remote.path(), in: repo)
        try await disk.git("push", "--quiet", "--set-upstream", "origin", "main", in: repo)
        try await disk.git("switch", "--quiet", "--create", "feature/image-paste", in: repo)
        try disk.write("shared.txt", "two\n", in: repo)
        let project = await disk.open(repo)
        let review = disk.center.store(for: project)
        review.review(project.main)
        #expect(await eventually { review.foundBase != nil && !review.isLoading })
        #expect(review.foundBase == ReviewBase(name: "main", source: .defaultBranch))
        #expect(review.compareBase == "main")
    }

    @Test("Your branch on master, origin without HEAD but with main and master, shows what is not pushed")
    func conventionalBranchWithoutRemoteHead() async throws {
        let disk = try await DiskWorkspaces()
        let repo = try await oldBranchBesideMain(disk)
        let project = await disk.open(repo)
        let review = disk.center.store(for: project)
        review.review(project.main)
        #expect(await eventually { review.foundBase != nil && !review.isLoading })
        #expect(review.foundBase == ReviewBase(name: "origin/master", source: .notPushed))
    }

    @Test("Your branch on master with origin/HEAD on main still compares with origin/main")
    func conventionalBranchWithRemoteHeadOnMain() async throws {
        let disk = try await DiskWorkspaces()
        let repo = try await oldBranchBesideMain(disk)
        try await disk.git("remote", "set-head", "origin", "main", in: repo)
        let project = await disk.open(repo)
        let review = disk.center.store(for: project)
        review.review(project.main)
        #expect(await eventually { review.foundBase != nil && !review.isLoading })
        #expect(review.foundBase == ReviewBase(name: "origin/main", source: .defaultBranch))
    }

    /// A repository on `master` whose origin, added by hand without HEAD, has `main` and `master`.
    private func oldBranchBesideMain(_ disk: DiskWorkspaces) async throws -> URL {
        let repo = disk.repo()
        let remote = disk.base.appending(path: "remote.git", directoryHint: .isDirectory)
        try await disk.git("init", "--quiet", "--bare", "--initial-branch=main", remote.path(), in: disk.base)
        try await disk.git("remote", "add", "origin", remote.path(), in: repo)
        try await disk.git("push", "--quiet", "origin", "main", in: repo)
        try await disk.git("switch", "--quiet", "--create", "master", in: repo)
        try await disk.git("branch", "--quiet", "--delete", "main", in: repo)
        try disk.write("shared.txt", "two\n", in: repo)
        try await disk.git("commit", "--quiet", "--all", "--message", "two", in: repo)
        try await disk.git("push", "--quiet", "--set-upstream", "origin", "master", in: repo)
        return repo
    }
}
