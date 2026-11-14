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
}
