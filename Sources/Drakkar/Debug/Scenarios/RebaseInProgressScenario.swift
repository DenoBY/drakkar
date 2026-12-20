#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A rebase of main stopped on a conflict at its second commit of three: `main · rebasing 2/3` in the title bar, `main` under YOUR BRANCH and in the Commit window though HEAD is
/// detached, the yellow bar there with Abort · Skip · Continue, Commit grey; Abort asks and puts main back
/// on the commit it was on.
///
/// Drakkar starts no rebase that conflicts (Update project undoes its own), so git starts it.
enum RebaseInProgressScenario {
    static let file = "README.md"
    static let stopped = "Rebase onto release stopped at commit 2 of 3 · 1 file with conflicts"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/CommitDialog.swift",
            "Sources/DrakkarUI/Git/OperationBar.swift",
            "Sources/DrakkarUI/Git/GitViews.swift",
            "Sources/DrakkarUI/Review/CheckTree.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
            "Sources/DrakkarUI/Components/FileIcons/",
            "Sources/DrakkarState/Git/CommitStore.swift",
            "Sources/DrakkarState/Git/AskFirst.swift",
            "Sources/DrakkarState/Git/OperationText.swift",
            "Sources/DrakkarState/App/NamedCommand.swift",
            "Sources/DrakkarState/Review/FileChecks.swift",
            "Sources/DrakkarState/Project/Git/ProjectGitState+Operation.swift",
            "Sources/DrakkarState/TreeNavigation.swift",
        ),
        summary: "A rebase stopped at commit 2 of 3: main · rebasing 2/3, the bar in Commit, Abort puts main back"
    ) { s in
        let repo = try await s.prepare("Make shop: release changes the title, main has three commits, the 2nd too") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.git(["switch", "-q", "-c", "release"], in: repo)
            try await s.disk.commit("Release title", writing: [file: "# shop release\n"], in: repo)
            try await s.disk.git(["switch", "-q", "main"], in: repo)
            try await s.disk.commit("Add one", writing: ["one.txt": "one\n"], in: repo)
            try await s.disk.commit("Main title", writing: [file: "# shop main\n"], in: repo)
            try await s.disk.commit("Add three", writing: ["three.txt": "three\n"], in: repo)
            return repo
        }
        let before = try await s.prepare("Start git rebase release on main; it stops at commit 2 of 3") {
            let head = try await s.disk.hash(in: repo)
            try await s.disk.stopOnConflict(["rebase", "release"], leaving: "rebase-merge", in: repo)
            return head
        }
        // Not `openProject`: HEAD is detached while git rebases, so the main checkout has no branch to read.
        var opened: NSWindow?
        try await s.step("Open shop as Finder hands a folder over") {
            s.user.openFromFinder(repo)
        } expect: {
            let project = try s.ui.project(at: repo)
            try s.check(project.repository.isGit, "shop read as git", got: "\(project.repository)")
            try s.check(project.gitState.inProgress != nil, "the stopped rebase read", got: "not yet")
            opened = try s.ui.projectWindow(of: repo)
        }
        let window = try s.found(opened, "the project window")

        try await s.step("Look at the branch in the title bar and under YOUR BRANCH") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.titleBranch(in: window).text,
                "main · rebasing 2/3",
                "the title bar"
            )
            // HEAD is detached, but the row shows the branch being rebased.
            try ScenarioCheckFailure.requireEqual(try s.ui.mainRowTexts(in: window).first, "main", "YOUR BRANCH")
        }

        try await s.step("Press ⌘K (Commit…)") {
            try s.user.press("k", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try ScenarioCheckFailure.requireEqual(
                try s.ui.branchTitleTexts(in: dialog).first,
                "main",
                "the branch Commit goes to"
            )
            let bar = try s.ui.requireOperationBar(stopped, in: window)
            try s.check(bar.isDescendant(of: dialog), "the bar in the Commit window", got: "elsewhere")
            for (title, enabled) in [("Abort", true), ("Skip", true), ("Continue", false)] {
                let button = try s.ui.button(title, in: window, inside: bar)
                try s.check(
                    button.isEnabled == enabled,
                    "\(title) \(enabled ? "enabled" : "grey")",
                    got: button.isEnabled ? "enabled" : "grey"
                )
            }
            let commit = try s.ui.button("Commit", in: window, inside: dialog)
            try s.check(!commit.isEnabled, "Commit grey while the rebase waits", got: "enabled")
        }
        await s.shot("rebase-bar", of: window)

        try await s.step("Click Abort") {
            let bar = try s.ui.requireOperationBar(stopped, in: window)
            try s.user.press(try s.ui.button("Abort", in: window, inside: bar))
        } expect: {
            let dialog = try s.ui.requireDialog("Abort the rebase?", in: window)
            // Stopped on the conflicts of commit 2, git has replayed only commit 1.
            _ = try s.ui.label(
                "main goes back to where it was before the rebase; commit 1 replayed so far is dropped.",
                in: window,
                inside: dialog
            )
            _ = try s.ui.label("Resolutions in 1 file are lost.", in: window, inside: dialog)
        }

        try await s.step("Confirm Abort") {
            let dialog = try s.ui.requireDialog("Abort the rebase?", in: window)
            try s.user.press(try s.ui.button("Abort", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Abort the rebase?", in: window) == nil, "the question closed", got: "still open")
            let rebasing = try await s.disk.hasGitPath("rebase-merge", in: repo)
            try s.check(!rebasing, "no rebase-merge", got: "still there")
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), before, "HEAD")
            try ScenarioCheckFailure.requireEqual(try await s.disk.currentBranch(of: repo), "main", "git's branch")
            let status = try await s.disk.porcelainStatus(of: repo)
            try s.check(status.isEmpty, "git status clean", got: status)
            try s.check(s.ui.operationBar(in: window) == nil, "no bar", got: s.ui.operationBar(in: window)?.text ?? "")
            try ScenarioCheckFailure.requireEqual(try s.ui.titleBranch(in: window).text, "main", "the title bar")
            try ScenarioCheckFailure.requireEqual(try s.ui.mainRowTexts(in: window).first, "main", "YOUR BRANCH")
            let commit = try s.ui.requireDialog("Commit to", in: window)
            try ScenarioCheckFailure.requireEqual(
                try s.ui.branchTitleTexts(in: commit).first,
                "main",
                "the branch Commit goes to"
            )
        }
        await s.shot("aborted", of: window)
    }
}
#endif
