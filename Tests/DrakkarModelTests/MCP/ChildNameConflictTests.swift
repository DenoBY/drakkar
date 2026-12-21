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
                == "A branch named feature/blocks exists already in api. Pick another name."
        )
    }

    @Test("The checks go in one order: main, a numbered name, the same call, a workspace's name, then each branch")
    func order() {
        let holder = TrashedBranchHolder(workspace: "old", undoLeft: nil)
        let api = ChildNameHolders(project: "api", names: ["login", "main-2"], branches: ["feature/login", "fix/a"])
        let web = ChildNameHolders(project: "web", names: ["form"], branches: ["feature/form"]) {
            $0 == "feature/old" ? holder : nil
        }
        let conflict = { (name: String, branch: String, chosen: Set<String>) in
            ChildWorkspaceNaming.conflict(name, branch: branch, chosen: chosen, in: [api, web])
        }
        #expect(conflict("Main", "feature/main", []) == .mainCheckout)
        #expect(conflict("ws-3", "feature/login", ["ws-3"]) == .numbered)
        #expect(conflict("Login", "feature/login", ["login"]) == .sameCall)
        #expect(conflict("form", "feature/login", []) == .workspace(project: "web"))
        #expect(conflict("login", "feature/form", []) == .workspace(project: "api"))
        #expect(conflict("form-2", "feature/form", []) == .branch("feature/form", project: "web"))
        #expect(conflict("old", "feature/old", []) == .trashedBranch("feature/old", project: "web", holder: holder))
        #expect(conflict("a", "fix/a", []) == .branch("fix/a", project: "api"))
        #expect(conflict("free", "feature/free", ["other"]) == nil)
    }

    @Test("A base names the main checkout by its branch, and as main while no branch has that name")
    func mainBase() {
        #expect(ChildWorkspaceNaming.readsMainCheckout("develop", mainBranch: "develop", branches: ["develop"]))
        #expect(ChildWorkspaceNaming.readsMainCheckout("main", mainBranch: "develop", branches: ["develop"]))
        #expect(!ChildWorkspaceNaming.readsMainCheckout("main", mainBranch: "develop", branches: ["develop", "main"]))
        #expect(!ChildWorkspaceNaming.readsMainCheckout("feature/a", mainBranch: nil, branches: []))
    }
}
