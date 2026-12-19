import DrakkarModel
import Testing

@testable import DrakkarState

@MainActor
struct BranchRefsReadTests {
    @Test
    func theBranchesReadLastStayUntilTheRefsMoveAndAreReadAgain() async {
        let harness = Harness(repository: FakeRepository(branches: ["main", "old"]))
        let project = await harness.open()
        #expect(project.branchRefsAreStale)
        #expect(project.lastBranchRefs.isEmpty)

        _ = await project.branchRefs()
        #expect(!project.branchRefsAreStale)
        #expect(Set(project.lastBranchRefs.map(\.name)) == ["main", "old"])

        harness.git.repository.withLock { $0.branches = ["main"] }
        await project.refreshGit()
        #expect(project.branchRefsAreStale)
        #expect(Set(project.lastBranchRefs.map(\.name)) == ["main", "old"])

        _ = await project.branchRefs()
        #expect(!project.branchRefsAreStale)
        #expect(project.lastBranchRefs.map(\.name) == ["main"])
    }
}
