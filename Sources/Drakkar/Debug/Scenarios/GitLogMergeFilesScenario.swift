#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The files of a merge commit in the Git log: on top what the merge changed against every
/// parent, a conflict resolved by hand; under them a closed group per parent, `Changes to <hash> <subject>  N files`;
/// a clean merge has none of its own, FILES without a number and `merged cleanly` under its message; a file of the
/// second parent's group opens a tab of its diff against that parent.
enum GitLogMergeFilesScenario {
    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/MergeParentGroups.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarState/Git/GitLogPanelState.swift",
            "Sources/DrakkarUI/Git/GitCommitMessage.swift",
            "Sources/DrakkarUI/Git/GitCommitDetails.swift",
            "Sources/DrakkarState/Git/GitLogStore.swift",
            "Sources/DrakkarState/Git/GitLogStore+Projects.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Details.swift",
            "Sources/DrakkarState/Review/ReviewStore+Commit.swift",
            "Sources/DrakkarUI/Review/ReviewCommitChip.swift",
            "Sources/DrakkarUI/Git/CommitDiffTabView.swift",
            "Sources/DrakkarState/Git/CommitFileDiff.swift",
        ).adding(Scenarios.hostGit),
        summary:
            "Git log merge commit: a hand-resolved file on top, a closed group per parent; a clean merge shows FILES, "
            + "merged cleanly and its groups; a file of the second parent's group opens a tab against that parent"
    ) { s in
        let (repo, fixParent) = try await s.prepare(
            "Make shop: main merges fix cleanly, then clash with README.md resolved by hand"
        ) {
            let repo = try await s.disk.makeGitRepository("shop")
            _ = try await s.disk.git(["switch", "-q", "-c", "fix"], in: repo)
            try await s.disk.commit("Fix receipts", writing: ["fix.txt": "fix\n"], in: repo)
            let fix = try await s.disk.hash(in: repo)
            _ = try await s.disk.git(["switch", "-q", "main"], in: repo)
            try await s.disk.commit("Main work", writing: ["m.txt": "main\n"], in: repo)
            _ = try await s.disk.git(["merge", "-q", "--no-edit", "fix"], in: repo)
            _ = try await s.disk.git(["switch", "-q", "-c", "clash"], in: repo)
            try await s.disk.commit("Clash", writing: ["README.md": "# clash\n"], in: repo)
            _ = try await s.disk.git(["switch", "-q", "main"], in: repo)
            try await s.disk.commit("Readme", writing: ["README.md": "# main\n"], in: repo)
            _ = try? await s.disk.git(["merge", "-q", "clash"], in: repo)
            try s.disk.write("# both\n", to: "README.md", in: repo)
            _ = try await s.disk.git(["add", "README.md"], in: repo)
            _ = try await s.disk.git(["commit", "-q", "--no-edit"], in: repo)
            return (repo, fix)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Press ⌘9 (Git Log)") {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(project.viewState.isGitLogOpen, "the Git log open", got: "closed")
            _ = try s.found(s.ui.labels("1 FILE", in: window).first, "the header 1 FILE")
            let own = try s.found(s.ui.drawnRows(inListLabeled: "Changed files", in: window), "the merge's own files")
            try ScenarioCheckFailure.requireEqual(
                own.map(\.name).filter { $0.hasPrefix("README") }.count,
                1,
                "README.md"
            )
            let groups = groupRows(in: window, s: s)
            try s.check(groups.count == 2, "a group per parent", got: groups.map(\.label).joined(separator: " | "))
            try s.check(
                groups.allSatisfy { $0.label.hasSuffix(", collapsed") },
                "both closed",
                got: groups.map(\.label).joined(separator: " | ")
            )
            _ = try s.found(
                s.ui.labels("Merge of clash · 1 file resolved by hand", in: window).first,
                "the line Merge of clash · 1 file resolved by hand"
            )
        }
        await s.shot("resolved-by-hand", of: window)

        try await s.step("Click the first group") {
            try s.user.press(try s.found(groupRows(in: window, s: s).first?.view, "the first group"))
        } expect: {
            let first = try s.found(groupRows(in: window, s: s).first, "the first group")
            try s.check(first.label.hasSuffix(", expanded"), "the group open", got: first.label)
        }
        await s.shot("group-open", of: window)

        try await s.step("Click the merge of fix") {
            try s.user.press(try s.ui.drawnRow("Merge branch 'fix'", inListLabeled: "Commits", in: window))
        } expect: {
            _ = try s.found(s.ui.labels("FILES", in: window).first, "the header FILES without a number")
            _ = try s.found(s.ui.labels("Merge of fix · merged cleanly", in: window).first, "merged cleanly")
            let groups = groupRows(in: window, s: s)
            try s.check(
                groups.count == 2 && groups.allSatisfy { $0.label.hasSuffix(", collapsed") },
                "two groups, closed again",
                got: groups.map(\.label).joined(separator: " | ")
            )
        }
        await s.shot("merged-cleanly", of: window)

        let short = String(fixParent.prefix(7))
        try await s.step("Click the second group, Changes to \(short)") {
            try s.user.press(try s.found(groupRows(in: window, s: s).last?.view, "the second group"))
        } expect: {
            _ = try s.ui.drawnRow("m.txt · added", inListLabeled: "Changes to \(short)", in: window)
        }

        try await s.step("Click m.txt in it") {
            try s.user.press(try s.ui.drawnRow("m.txt · added", inListLabeled: "Changes to \(short)", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            let file = try s.found(project.activeTab?.commitFile, "a tab of a commit's file in front")
            try ScenarioCheckFailure.requireEqual(file.path, "m.txt", "the file of the tab")
            try ScenarioCheckFailure.requireEqual(file.parent, fixParent, "the parent the diff is against")
            _ = try s.found(
                s.ui.labels("· vs \(short)", in: window).first(where: UIProbe.isOnScreen),
                "the commit chip · vs \(short)"
            )
        }
        await s.shot("tab-vs-parent", of: window)
    }

    /// The rows of the groups of the selected merge commit, top to bottom.
    private static func groupRows(in window: NSWindow, s: ScenarioContext) -> [(view: NSView, label: String)] {
        s.ui.views(in: window).compactMap { view in
            guard view.accessibilityRole() == .button, let label = view.accessibilityLabel(),
                label.hasPrefix("Changes to ")
            else { return nil }
            return (view, label)
        }
    }
}
#endif
