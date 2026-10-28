import Testing

@testable import DrakkarUI

@MainActor
@Suite("The branch tick of the Delete dialog")
struct DeleteBranchTickTests {
    @Test("Without agents' copies it names the branch and its lost commits; with them, the branches it takes")
    func title() {
        #expect(DeleteDialog.branchTickTitle(of: "workspace", commits: 0, copyBranches: 0) == "Delete the branch too")
        #expect(
            DeleteDialog.branchTickTitle(of: "workspace", commits: 2, copyBranches: 0)
                == "Delete the branch too and lose 2 commits"
        )
        #expect(
            DeleteDialog.branchTickTitle(of: "workspace", commits: 3, copyBranches: 1)
                == "Delete the branches too: the workspace's and 1 agent copy's"
        )
        #expect(
            DeleteDialog.branchTickTitle(of: "workspace", commits: 3, copyBranches: 2)
                == "Delete the branches too: the workspace's and 2 agent copies'"
        )
    }
}
