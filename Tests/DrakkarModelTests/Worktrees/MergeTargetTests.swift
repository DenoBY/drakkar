import DrakkarModel
import Foundation
import Testing

/// Where a workspace's Merge goes, by the one rule the window and a host's engine share.
@Suite("Merge target")
struct MergeTargetTests {
    private let root = URL(filePath: "/projects/app", directoryHint: .isDirectory)
    private let parentFolder = URL(filePath: "/projects/workspaces/ws-1", directoryHint: .isDirectory)

    private func facts(
        parent: MergeTargetFacts.Parent? = nil,
        base: String? = nil,
        local: Set<String>? = nil,
        mainWorking: String? = "main"
    ) -> MergeTargetFacts {
        MergeTargetFacts(
            root: root,
            mainBranch: "main",
            mainWorkingBranch: mainWorking,
            parent: parent,
            recordedBase: base,
            localBranches: local
        )
    }

    @Test("A child goes into the branch its parent works on, a rebase stopped there included")
    func parent() {
        let target = MergeTarget.of(facts(parent: .init(folder: parentFolder, workingBranch: "feature/form"))) { _ in
            nil
        }
        #expect(target == MergeTarget(branch: "feature/form", folder: parentFolder, isParent: true))
        #expect(target.name == "form")
        #expect(!target.isMainCheckout)
    }

    @Test("A parent on a detached HEAD has no branch to merge into: main takes its place")
    func detachedParent() {
        let target = MergeTarget.of(facts(parent: .init(folder: parentFolder, workingBranch: nil))) { _ in nil }
        #expect(target == MergeTarget(branch: "main", folder: root, isParent: false))
        #expect(target.isMainCheckout)
    }

    @Test("A base checked out nowhere is merged without a folder; one checked out elsewhere is named")
    func recordedBase() {
        let nowhere = MergeTarget.of(facts(base: "release", local: ["main", "release"])) { _ in nil }
        #expect(nowhere == MergeTarget(branch: "release", folder: root, isParent: false, checkout: .nowhere))
        #expect(nowhere.revision == "refs/heads/release")
        let elsewhere = MergeTarget.of(facts(base: "release", local: ["main", "release"])) { branch in
            branch == "release" ? "ws-4" : nil
        }
        #expect(elsewhere.checkout == .elsewhere("ws-4"))
        #expect(elsewhere.branch == "release")
    }

    @Test("A base that is no local branch, or main's own, goes into the main checkout's branch")
    func baseIsMain() {
        let here = MergeTarget(branch: "main", folder: root, isParent: false)
        #expect(MergeTarget.of(facts(base: "origin/main", local: ["main"])) { _ in nil } == here)
        #expect(MergeTarget.of(facts(base: "release", local: nil)) { _ in nil } == here)
        #expect(MergeTarget.of(facts(base: "main", local: ["main"])) { _ in "ws-2" } == here)
        #expect(MergeTarget.of(facts(base: "fix", local: ["fix"], mainWorking: "fix")) { _ in nil } == here)
    }

    @Test("Its agent files go back to its target's folder at its branch, in place of a parent gone for good")
    func agentFilesBase() {
        let target = MergeTarget(branch: "main", folder: root, isParent: false)
        #expect(
            target.agentFilesBase(replacing: parentFolder)
                == AgentFilesBase(folder: root, ref: "main", replacing: parentFolder)
        )
    }
}
