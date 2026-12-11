import DrakkarModel
import Foundation
import Testing

struct ChildNameConflictTests {
    @Test("A branch a deleted workspace holds in the trash says whose it is and when it is free, not just taken")
    func trashedBranch() {
        let waiting = ChildNameConflict.trashedBranch(
            "feature/blocks",
            project: "api",
            holder: TrashedBranchHolder(workspace: "blocks-constructor", undoLeft: .milliseconds(94_200))
        )
        #expect(
            waiting.message(for: "blocks")
                == "Branch feature/blocks in api belongs to workspace blocks-constructor, deleted moments ago and kept "
                + "in the trash for the user's Undo for 95 more seconds; create blocks again after that, or pick "
                + "another name. Leave the branch to Drakkar: deleting it yourself would take away the user's Undo."
        )
        let lastSecond = ChildNameConflict.trashedBranch(
            "feature/blocks",
            project: "api",
            holder: TrashedBranchHolder(workspace: "blocks", undoLeft: .zero)
        )
        #expect(lastSecond.message(for: "blocks").contains("for 1 more second;"))
        let erasing = ChildNameConflict.trashedBranch(
            "feature/blocks",
            project: "api",
            holder: TrashedBranchHolder(workspace: "blocks", undoLeft: nil)
        )
        #expect(
            erasing.message(for: "blocks")
                == "Branch feature/blocks in api belongs to workspace blocks, deleted moments ago; Drakkar is erasing "
                + "it from the trash now. Create blocks again shortly, or pick another name. Leave the branch to "
                + "Drakkar: deleting it yourself would take away the user's Undo."
        )
        #expect(
            ChildNameConflict.branch("feature/blocks", project: "api").message(for: "blocks")
                == "Branch feature/blocks already exists in api. Pick another name."
        )
    }
}
