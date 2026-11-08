import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("Branches that hold a commit", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitBranchesContainingTests {
    let git = TempRepository.client

    @Test("Local and remote branches that hold the commit, HEAD first when it does, without the remote's HEAD")
    func localRemoteAndHead() async throws {
        let origin = try await TempRepository()
        try origin.write("a.txt", "a")
        let base = try await origin.commitAll("base")
        let repo = try await TempRepository(initialise: false)
        try await TempRepository.git(
            ["clone", "--quiet", origin.url.path(percentEncoded: false), repo.url.path(percentEncoded: false)],
            in: origin.url
        )
        try await repo.git("switch", "--quiet", "-c", "feature")
        try repo.write("b.txt", "b")
        let feature = try await repo.commitAll("feature")
        try await repo.git("branch", "--quiet", "other", base)

        let holdingBase = try await git.branches(containing: base, in: repo.url)
        #expect(holdingBase == ["HEAD", "feature", "main", "other", "origin/main"])
        #expect(try await git.branches(containing: feature, in: repo.url) == ["HEAD", "feature"])

        try await repo.git("switch", "--quiet", "other")
        #expect(try await git.branches(containing: feature, in: repo.url) == ["feature"])

        try await repo.git("switch", "--quiet", "--detach", feature)
        #expect(try await git.branches(containing: feature, in: repo.url) == ["HEAD", "feature"])
    }

    @Test("A commit no branch holds any more is in none")
    func noBranch() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "a")
        try await repo.commitAll("base")
        try await repo.git("switch", "--quiet", "--detach")
        try repo.write("a.txt", "b")
        let lost = try await repo.commitAll("lost")
        try await repo.git("switch", "--quiet", "main")
        #expect(try await git.branches(containing: lost, in: repo.url).isEmpty)
    }
}
