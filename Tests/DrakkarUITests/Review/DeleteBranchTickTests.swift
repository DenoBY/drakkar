import AppKit
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The ticks of the Delete dialogs")
struct DeleteBranchTickTests {
    private static func tick(_ scope: DeleteConsent.BranchTick.Scope, commits: Int) -> DeleteConsent.BranchTick {
        DeleteConsent.BranchTick(scope: scope, branch: "ws-4", commits: commits)
    }

    @Test("Without agents' copies it names the branch and its lost commits; with them, the branches it takes")
    func title() {
        func title(commits: Int, copyBranches: Int) -> String {
            DeleteDialogWords.title(
                of: Self.tick(.worktree(copyBranches: copyBranches), commits: commits),
                worktreeNoun: "workspace"
            )
        }
        #expect(title(commits: 0, copyBranches: 0) == "Delete the branch too")
        #expect(title(commits: 2, copyBranches: 0) == "Delete the branch too and lose 2 commits")
        #expect(title(commits: 3, copyBranches: 1) == "Delete the branches too: the workspace's and 1 agent copy's")
        #expect(title(commits: 3, copyBranches: 2) == "Delete the branches too: the workspace's and 2 agent copies'")
    }

    @Test("A workspace of several repositories names the branches of every project")
    func groupTitle() {
        #expect(
            DeleteDialogWords.title(of: Self.tick(.everyProject, commits: 0), worktreeNoun: "workspace")
                == "Delete the branches too"
        )
        #expect(
            DeleteDialogWords.title(of: Self.tick(.everyProject, commits: 1), worktreeNoun: "workspace")
                == "Delete the branches too and lose 1 commit"
        )
    }

    @Test("The hint under the branch tick says what git does with the tick off and on")
    func hint() {
        let off = "Off: git branch -d only, which keeps a branch that is not merged."
        let one = Self.tick(.worktree(copyBranches: 0), commits: 1)
        #expect(DeleteDialogWords.hint(of: one, isOn: false) == off)
        #expect(DeleteDialogWords.hint(of: Self.tick(.everyProject, commits: 2), isOn: false) == off)
        #expect(
            DeleteDialogWords.hint(of: one, isOn: true)
                == "git branch -D: the 1 commit is on no other branch and not on origin."
        )
        #expect(
            DeleteDialogWords.hint(of: Self.tick(.worktree(copyBranches: 0), commits: 2), isOn: true)
                == "git branch -D: the 2 commits are on no other branch and not on origin."
        )
        #expect(
            DeleteDialogWords.hint(of: Self.tick(.worktree(copyBranches: 0), commits: 0), isOn: true)
                == "git branch -D: its commits stay on other branches or on origin."
        )
        #expect(
            DeleteDialogWords.hint(of: Self.tick(.everyProject, commits: 2), isOn: true)
                == "git branch -D in every project."
        )
    }

    private static func consent(losesWork: Bool, branchTick: DeleteConsent.BranchTick?) -> DeleteConsent {
        DeleteConsent(
            defaultChoice: RemovalChoice(),
            losesUnlistedWork: losesWork,
            branchTick: branchTick,
            outcome: { _ in .ready }
        )
    }

    @Test("Each tick stands over its hint, and only the ticks the removal needs are there")
    func rows() {
        let branch = Self.tick(.worktree(copyBranches: 0), commits: 2)
        let none = DeleteDialogParts.ticks(
            of: Self.consent(losesWork: false, branchTick: nil),
            worktreeNoun: "workspace"
        ) { _, _ in }
        #expect(none.isEmpty)
        let both = DeleteDialogParts.ticks(
            of: Self.consent(losesWork: true, branchTick: branch),
            worktreeNoun: "workspace"
        ) { _, _ in }
        #expect(both.map { $0.view is Checkbox } == [true, false, true, false])
        #expect((both[1].view as? TextLabel)?.stringValue == "Without the tick nothing is deleted: Delete stays off.")
        #expect(
            (both[3].view as? TextLabel)?.stringValue
                == "Off: git branch -d only, which keeps a branch that is not merged."
        )
        #expect(both[1].indent == ReviewMetrics.checkboxHint)
        #expect(both[3].indent == ReviewMetrics.checkboxHint)
    }

    @Test("A click on a tick tells which one changed")
    func click() throws {
        var consent = Self.consent(losesWork: true, branchTick: Self.tick(.everyProject, commits: 0))
        var changes: [DeleteConsent.Tick] = []
        let items = DeleteDialogParts.ticks(of: consent, worktreeNoun: "workspace") { tick, isOn in
            consent.set(tick, to: isOn)
            changes.append(tick)
        }
        let boxes = items.compactMap { $0.view as? Checkbox }
        #expect(boxes.map(\.isOn) == [false, false])
        for box in boxes { #expect(box.accessibilityPerformPress()) }
        #expect(changes == [.work, .branch])
        #expect(consent.losesWork)
        #expect(consent.losesBranch)
        let ticked = DeleteDialogParts.ticks(of: consent, worktreeNoun: "workspace") { _, _ in }
        #expect(ticked.compactMap { ($0.view as? Checkbox)?.isOn } == [true, true])
        #expect((ticked[3].view as? TextLabel)?.stringValue == "git branch -D in every project.")
    }
}
