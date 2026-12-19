import DrakkarModel
import Testing

@testable import DrakkarState

@MainActor
struct BranchRefsReadTests {
    @Test
    func theBranchesReadLastStayUntilTheRefsMoveAndAreReadAgain() async {
        let harness = Harness(repository: FakeRepository(branches: ["main", "old"]))
        let project = await harness.open()
        #expect(project.gitState.branchRefsAreStale)
        #expect(project.gitState.lastBranchRefs.isEmpty)

        _ = await project.gitState.branchRefs()
        #expect(!project.gitState.branchRefsAreStale)
        #expect(Set(project.gitState.lastBranchRefs.map(\.name)) == ["main", "old"])

        harness.git.repository.withLock { $0.branches = ["main"] }
        await project.refreshGit()
        #expect(project.gitState.branchRefsAreStale)
        #expect(Set(project.gitState.lastBranchRefs.map(\.name)) == ["main", "old"])

        _ = await project.gitState.branchRefs()
        #expect(!project.gitState.branchRefsAreStale)
        #expect(project.gitState.lastBranchRefs.map(\.name) == ["main"])
    }
}
