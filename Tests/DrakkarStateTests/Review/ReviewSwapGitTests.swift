import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review of a branch the folder is not on, by git", .serialized)
struct ReviewSwapGitTests {
    private static let feature = "feature/export-csv"

    @Test("After merges both ways the branch shows what a pull request would, nothing uncommitted; the folder stays")
    func crissCross() async throws {
        let disk = try await DiskWorkspaces(repositories: ["repo"])
        let repo = disk.repo()
        func commit(_ path: String, on branch: String) async throws {
            try await disk.git("switch", "--quiet", branch, in: repo)
            try disk.write(path, "\(path)\n", in: repo)
            _ = try await disk.commitAll("Add \(path)", in: repo)
        }
        try await disk.git("branch", Self.feature, in: repo)
        try await commit("main.txt", on: "main")
        try await commit("export.txt", on: Self.feature)
        try await disk.git("branch", "feature-tip", in: repo)
        try await disk.git("merge", "--quiet", "--no-edit", "main", in: repo)
        try await disk.git("switch", "--quiet", "main", in: repo)
        try await disk.git("merge", "--quiet", "--no-edit", "--no-ff", "feature-tip", in: repo)
        let bases = try await disk.git("merge-base", "--all", "main", Self.feature, in: repo)
        #expect(bases.split(separator: "\n").count == 2)
        try await commit("store.txt", on: Self.feature)
        try await disk.git("switch", "--quiet", "main", in: repo)
        try disk.write("dirty.txt", "mine\n", in: repo)
        let project = await disk.open(repo)
        let review = disk.center.store(for: project)
        review.review(against: Self.feature, in: project)
        #expect(await eventually { !review.isLoading && review.files.contains { $0.path == "dirty.txt" } })

        review.swapSides()

        #expect(await eventually { !review.isLoading && !review.files.isEmpty && review.comparison.branch != nil })
        let fork = try await disk.git("merge-base", "main", Self.feature, in: repo)
        let expected = try await disk.git("diff", "--name-only", fork, Self.feature, in: repo)
        #expect(review.files.map(\.path) == expected.split(separator: "\n").map(String.init).sorted())
        #expect(review.files.contains { $0.path == "store.txt" } && !review.files.contains { $0.path == "dirty.txt" })
        #expect(try await disk.git("branch", "--show-current", in: repo) == "main")
    }

    @Test("A branch without a common commit says so in place of git's failure")
    func unrelated() async throws {
        let disk = try await DiskWorkspaces(repositories: ["repo"])
        let repo = disk.repo()
        try await disk.git("switch", "--quiet", "--orphan", "pages", in: repo)
        try disk.write("index.html", "<p>\n", in: repo)
        _ = try await disk.commitAll("Start pages", in: repo)
        try await disk.git("switch", "--quiet", "main", in: repo)
        let project = await disk.open(repo)
        let review = disk.center.store(for: project)
        review.review(against: "pages", in: project)
        #expect(await eventually { !review.isLoading })
        review.swapSides()
        #expect(await eventually { !review.isLoading && review.comparison.branch != nil })
        #expect(
            review.loadError == "pages and main have no commits in common: there is nothing to compare."
        )
        #expect(review.files.isEmpty)
    }

    @Test("In a folder of several the sides swap for the one project shown; All projects goes back")
    func severalRepositories() async throws {
        let disk = try await DiskWorkspaces(repositories: ["shop/api", "shop/web"])
        let api = disk.repo("shop/api")
        try await disk.git("switch", "--quiet", "-c", Self.feature, in: api)
        try disk.write("src/export.py", "csv\n", in: api)
        _ = try await disk.commitAll("Export", in: api)
        try await disk.git("switch", "--quiet", "main", in: api)
        let root = await disk.open(disk.repo("shop"))
        for member in root.members { await member.refreshGit() }
        let review = disk.center.store(for: root)
        review.review(against: Self.feature, in: try #require(root.members.first { $0.project.name == "api" }))
        #expect(await eventually { !review.isLoading && review.aheadOfCopy != nil })
        #expect(review.aheadOfCopy?.detail == "feature/export-csv is 1 commit ahead.")

        review.swapSides()

        #expect(await eventually { !review.isLoading && review.files.map(\.path) == ["api/src/export.py"] })
        #expect(review.treeProjects.map(\.name) == ["api"])
        #expect(review.finishLine?.text == "Read only: the folder is on main")
        review.select("api/src/export.py")
        #expect(await eventually { review.selection?.newFileLines == ["csv"] })

        review.pickProject(nil)
        #expect(await eventually { !review.isLoading && review.comparison == .sinceBase })
        #expect(review.compareLabel?.opensBaseList == false)
        review.swapSides()
        #expect(review.comparison == .sinceBase)
    }
}
