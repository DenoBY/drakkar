import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Branch deletion question and notice")
struct BranchDeletionDialogTests {
    private static func local(_ name: String, current: Bool = false) -> BranchRef {
        BranchRef(name: name, fullName: "refs/heads/\(name)", kind: .local, target: "a1", isCurrent: current)
    }

    private static func remote(_ name: String) -> BranchRef {
        BranchRef(name: "origin/\(name)", fullName: "refs/remotes/origin/\(name)", kind: .remote, target: "b2")
    }

    private static func key(_ ref: BranchRef) -> BranchKey {
        BranchKey(project: nil, ref: ref.fullName)
    }

    /// Two unmerged, one merged into HEAD, one only into its upstream, two on origin, the current branch and one
    /// checked out in a worktree.
    private static let refs = [
        local("master", current: true), local("feature/escape-fields"), local("feature/worktree-fix"),
        local("wf-1"), local("wf-2"), local("wf-3"), remote("feature/escape-fields"), remote("wf-1"),
        remote("wf-3"),
    ]

    private static func plan(_ names: [String]) -> BranchDeletionPlan {
        let source = BranchSource(
            refs: refs,
            remotes: ["origin"],
            merged: MergedBranches(
                intoHead: ["master", "feature/worktree-fix"],
                intoUpstream: ["wf-3": "refs/remotes/origin/wf-3"]
            ),
            holders: ["wf-2": "ws-2"]
        )
        let keys = Set(refs.filter { names.contains($0.name) }.map(key))
        return BranchDeletionPlan.make(keys, sources: [nil: source], order: [nil])
    }

    @Test("The mixed case asks with each group, the commits each unmerged branch loses and why some stay")
    func mixedQuestion() {
        let plan = Self.plan([
            "master", "feature/escape-fields", "feature/worktree-fix", "wf-1", "wf-2", "wf-3",
            "origin/feature/escape-fields", "origin/wf-1",
        ])
        let lost = [Self.key(Self.local("feature/escape-fields")): 2, Self.key(Self.local("wf-1")): 0]
        let question = BranchDeletionQuestion(plan: plan, lost: lost)
        #expect(question.title == "Delete 6 branches?")
        #expect(
            question.intro
                == "Undo brings back the local branches for 2 minutes. The ones on origin are deleted for everyone "
                + "and do not come back."
        )
        #expect(
            question.groups == [
                .init(
                    header: "2 not merged — commits on no other branch",
                    lines: [
                        .init(name: "feature/escape-fields", word: "2 commits"), .init(name: "wf-1", word: "0 commits"),
                    ]
                ),
                .init(
                    header: "2 on origin — deleted on the server",
                    lines: [.init(name: "origin/feature/escape-fields"), .init(name: "origin/wf-1")]
                ),
                .init(
                    header: "2 merged into master",
                    lines: [.init(name: "feature/worktree-fix"), .init(name: "wf-3", word: "into origin/wf-3")]
                ),
                .init(
                    header: "2 kept",
                    lines: [
                        .init(name: "master", word: "current branch"),
                        .init(name: "wf-2", word: "checked out in a worktree"),
                    ]
                ),
            ]
        )
        #expect(question.confirm == "Delete anyway")
    }

    @Test("One remote branch is named in the title and told to go for everyone; without local work it says Delete")
    func remoteQuestion() {
        let question = BranchDeletionQuestion(plan: Self.plan(["origin/wf-1"]), lost: [:])
        #expect(question.title == "Delete origin/wf-1?")
        #expect(
            question.intro == "It is deleted on origin for everyone (git push origin --delete wf-1). There is no Undo."
        )
        #expect(question.groups.isEmpty)
        #expect(question.confirm == "Delete")
    }

    @Test("One unmerged branch tells how many commits it takes")
    func unmergedQuestion() {
        let branch = Self.local("feature/escape-fields")
        let question = BranchDeletionQuestion(plan: Self.plan([branch.name]), lost: [Self.key(branch): 1])
        #expect(question.title == "Delete feature/escape-fields?")
        #expect(question.intro == "It has 1 commit that is on no other branch. Undo brings it back for 2 minutes.")
        #expect(question.confirm == "Delete anyway")
    }

    @Test("Merged branches go with a notice that names where they were merged and what stayed")
    func mergedNotice() {
        let plan = Self.plan(["master", "feature/worktree-fix", "wf-3"])
        let undo = BranchDeletionUndo(branches: [])
        let result = BranchDeletionResult(plan: plan, deleted: plan.going, failures: [], undo: undo)
        let report = BranchDeletionReport(result: result)
        #expect(report.tone == .done)
        #expect(report.title == "Deleted 2 branches")
        #expect(report.detail == "All were merged.\nKept: master — current branch")
        #expect(report.alert == nil)
        let banner = NoticeContent.branchesDeleted(result).words(from: NoticeSource(projectName: "drakkar"))
        #expect(banner == report.words)
    }

    @Test("Locals and remote ones say which come back; a refused branch is a red line")
    func mixedNotice() {
        let plan = Self.plan(["feature/escape-fields", "feature/worktree-fix", "origin/wf-1"])
        let refused = plan.remote[0]
        let result = BranchDeletionResult(
            plan: plan,
            deleted: plan.merged + plan.unmerged,
            failures: [.init(item: refused, message: "protected branch")],
            undo: nil
        )
        let report = BranchDeletionReport(result: result)
        #expect(report.tone == .waiting)
        #expect(report.title == "Deleted 2 branches")
        #expect(report.detail == nil)
        #expect(report.alert == "origin/wf-1: protected branch")
    }

    @Test("A remote branch alone goes without Undo words")
    func remoteNotice() {
        let plan = Self.plan(["origin/wf-1"])
        let report = BranchDeletionReport(result: BranchDeletionResult(plan: plan, deleted: plan.going, failures: []))
        #expect(report.title == "Deleted origin/wf-1")
        #expect(report.detail == "Deleted on origin.")
    }

    @Test("An Undo that brought every branch back shows nothing; a refused one names why")
    func restoreNotice() {
        #expect(BranchDeletionReport(restore: BranchRestoreResult(restored: [], failureLines: [])) == nil)
        let failed = BranchDeletionReport(
            restore: BranchRestoreResult(restored: [], failureLines: ["wf-1: a branch named 'wf-1' already exists"])
        )
        #expect(failed?.title == "Could not bring back 1 branch")
        #expect(failed?.alert == "wf-1: a branch named 'wf-1' already exists")
    }
}
