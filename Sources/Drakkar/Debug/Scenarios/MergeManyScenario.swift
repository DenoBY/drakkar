#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Merge of a big workspace, 50 commits over 40 files, from the smallest window and one that fills the screen.
///
/// The Changes panel fits its header, its switch and its last line, the name over the diff gives way to Whole file /
/// Changes / Final, and the switch says how many commits are ahead in its tooltip. Merge into main… fits with Merge
/// whole, and still does once Show all lists every commit. In the big window Show all grows the dialog only to half the
/// window and the commits scroll in their own list while the switches stay put. Then main changes 25 of the files too:
/// Can't merge cleanly fits with Ask claude to resolve whole, which hands the task to the workspace's claude in its tab
/// and leaves main as it was.
enum MergeManyScenario {
    static let commits = 50
    static let files = 40
    static let conflicts = 25

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Review/ReviewDialogs.swift",
            "Sources/DrakkarUI/Review/ReviewDialogParts.swift",
            "Sources/DrakkarUI/Review/ReviewParts.swift",
            "Sources/DrakkarUI/Review/ReviewCoordinator.swift",
            "Sources/DrakkarUI/Review/ReviewDiffTabView.swift",
            "Sources/DrakkarUI/Review/ReviewFooter.swift",
            "Sources/DrakkarUI/Review/ReviewPanelView.swift",
            "Sources/DrakkarUI/Review/ReviewTargetChip.swift",
            "Sources/DrakkarUI/Review/MergeMessageEditor.swift",
            "Sources/DrakkarState/Review/ReviewStore.swift",
            "Sources/DrakkarState/Review/ReviewStore+Finish.swift",
            "Sources/DrakkarState/Review/Finish/ReviewFinish+Merge.swift",
            "Sources/DrakkarHost/Workspaces/EngineRemovals+Merge.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger+Checks.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger+Run.swift",
            "Sources/DrakkarHost/Workspaces/MergeStops.swift",
            "Sources/DrakkarProtocol/Workspaces/WorkspaceMerge.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceMerge.swift",
            "Sources/DrakkarState/Review/ReviewNaming.swift",
            "Sources/DrakkarState/Review/ReviewTypes.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
        ).adding(Scenarios.newWorkspace),
        summary:
            "A workspace with \(commits) commits over \(files) files in a 860×420 window: the Changes panel and the "
            + "line over the diff fit, notes put Send in place of Merge with Clear notes in its menu, Merge into main… fits "
            + "with Merge whole, Show all keeps it so; in a window that fills the screen Show all grows Merge "
            + "only to half the window and just the commits scroll; with \(conflicts) files in conflict Can’t "
            + "merge cleanly fits, Ask claude to resolve sends the task to the workspace's claude in its tab, "
            + "main untouched"
    ) { s in
        let repo = try await s.prepare("Make shop on main with \(files) files") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit(
                "Add the sources",
                writing: DiskProbe.numberedFiles(files, in: "src", version: "main"),
                in: repo
            )
            return repo
        }
        let window = try await s.openProject(repo)
        try await s.useSmallestWindow(window)
        let project = try s.ui.project(at: repo)
        let (workspace, pane) = try await MergeToolScenario.claudeInNewWorkspace(
            window: window,
            project: project,
            s: s
        )
        let name = workspace.name

        try await s.prepare("claude in \(name) makes \(commits) commits over the \(files) files") {
            let paths = DiskProbe.numberedFiles(files, in: "src", version: "").keys.sorted()
            try await s.disk.commitMany(commits, in: workspace.path) { index in
                let path = paths[(index - 1) % paths.count]
                return ("Rework source \(index)", [path: "\(path) by \(name), commit \(index)\n"])
            }
        }

        let file = "src/file-01.txt"
        try await s.step("Press ⌘4 (Review of the workspace)", within: .seconds(30)) {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
            // Merge into main… is on before Review has read the changes: the user waits for the files.
            _ = try s.ui.changedFileRow(file, in: window)
        }
        await s.shot("review", of: window)

        try await s.step("Look at the panel: its header, its switch and its last line fit") {
        } expect: {
            _ = try requirePanelFits(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                try s.ui.finishLine(in: window).hint,
                "No notes yet · click a line number or press ↵",
                "the tooltip of the last line"
            )
        }

        try await s.step("Click \(file) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(file, in: window))
        } expect: {
            let shown = try s.found(try s.ui.diffView(in: window).document, "a file in the diff")
            try ScenarioCheckFailure.requireEqual(shown.diff.change.path, file, "the file in the diff")
        }
        try await s.step("Press Return: into the diff") {
            s.user.type("\n", in: window)
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.hasKeyboard, "the diff has the keyboard", got: "\(s.ui.focus(in: window)) has it")
            let (name, modes) = try s.ui.diffHeader(in: window)
            try ScenarioCheckFailure.requireEqual(name, "file-01.txt", "the name over the diff")
            try requireSideBySide(try s.found(modes.superview, "the line over the diff"), last: modes, s: s)
        }
        try await s.step("Press Return: the note editor opens") {
            s.user.type("\n", in: window)
        } expect: {
            _ = try s.ui.button("Save", in: window)
        }
        try await s.step("Type “Check the totals” and click Save") {
            s.user.type("Check the totals", in: window)
            try s.user.press(try s.ui.button("Save", in: window))
        } expect: {
            let line = try s.ui.finishLine(in: window)
            try s.check(line.hint.hasPrefix("1 note in 1 file"), "1 note in 1 file in the tooltip", got: line.hint)
            let main = try s.ui.finishButton(in: window).main
            try s.check(main.title.hasPrefix("Send to \(AgentKind.claude.mark) "), "Send in front", got: main.title)
            _ = try requirePanelFits(in: window, s: s)
        }
        await s.shot("footer-with-a-note", of: window)

        try await s.step("Click ⌄ beside Send") {
            try s.user.press(try s.ui.finishButton(in: window).more)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                s.ui.menuTitles(in: window),
                ["Copy as markdown", "Clear notes", "Merge into main…", "Push branch", "Delete workspace…"],
                "the menu of the last line"
            )
        }
        try await s.step("Click Clear notes") {
            try s.user.press(try s.ui.menuItem("Clear notes", in: window))
        } expect: {
            let line = try s.ui.finishLine(in: window)
            try s.check(line.hint.hasPrefix("No notes yet"), "no notes", got: line.hint)
            _ = try s.ui.button("Merge into main…", in: window)
            _ = try requirePanelFits(in: window, s: s)
        }

        try await s.step("Click Merge into main…") {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            _ = try s.ui.button("Merge", in: window, inside: dialog)
            _ = try s.ui.label("\(commits - 5) more commits", in: window, inside: dialog)
        }
        await s.shot("merge-folded", of: window)

        try await s.step("Click Show all") {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Show all", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            _ = try s.ui.label("\(commits) commits", in: window, inside: dialog)
            let merge = try s.ui.button("Merge", in: window, inside: dialog)
            try s.check(merge.isEnabled, "Merge enabled", got: "disabled")
            // The oldest commit, at the end of the list, is reached by scrolling the list and the dialog.
            try UIProbe.revealWhole(try oldestCommit(in: dialog, s: s), "“Rework source 1”")
            let delete = try s.ui.checkbox("Delete workspace after merge", in: window, inside: dialog)
            try UIProbe.revealWhole(delete, "Delete workspace after merge")
        }
        await s.shot("merge-all-commits", of: window)

        try await cancelMerge(in: window, s: s)
        try await s.useWholeScreen(window)

        try await s.step("Look at the panel in the window that fills the screen: all of it whole") {
        } expect: {
            let compare = try requirePanelFits(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                try s.ui.finishLine(in: window).text,
                "No notes yet",
                "the words of the last line"
            )
            try s.check(
                compare.frame.width >= compare.fittingSize.width - 0.5,
                "Uncommitted | vs main at its full width \(compare.fittingSize.width)",
                got: "\(compare.frame.width)"
            )
            let tips = UIProbe.subtree(compare).compactMap(\.toolTip)
            try s.check(
                tips.contains { $0.contains("\(commits) commits ahead of main") },
                "“\(commits) commits ahead of main” in the tooltip of vs main",
                got: tips.joined(separator: " | ")
            )
        }
        await s.shot("review-whole-screen", of: window)

        var folded: CGFloat = 0
        try await s.step("Click Merge into main… in the window that fills the screen") {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            _ = try s.ui.label("\(commits - 5) more commits", in: window, inside: dialog)
            folded = dialog.frame.height
        }

        try await s.step("Click Show all in the window that fills the screen") {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Show all", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            _ = try s.ui.label("\(commits) commits", in: window, inside: dialog)
            let half = try s.found(dialog.superview, "the dialog's host").bounds.height / 2
            // Folded, the dialog is as tall as its switches and five commits: the least it takes.
            let tallest = max(half, folded)
            try s.check(
                dialog.frame.height <= tallest + 0.5,
                "the dialog at most \(Int(tallest)) tall: half the window, or its switches and five commits",
                got: "\(Int(dialog.frame.height))"
            )
            let oldest = try oldestCommit(in: dialog, s: s)
            // A row scrolled out of a nested list keeps a visible rect of the list's size beside its bounds.
            try s.check(
                !oldest.visibleRect.intersects(oldest.bounds),
                "“Rework source 1” out of sight",
                got: "\(NSStringFromRect(oldest.visibleRect.intersection(oldest.bounds))) of it shown"
            )
            let delete = try s.ui.checkbox("Delete workspace after merge", in: window, inside: dialog)
            try UIProbe.requireWhole(delete, "Delete workspace after merge")
            let place = delete.convert(delete.bounds, to: nil)
            // Scrolling to the oldest commit moves only the list: the switches and Merge stay.
            try UIProbe.revealWhole(oldest, "“Rework source 1”")
            try UIProbe.requireWhole(delete, "Delete workspace after merge, after scrolling the commits")
            try ScenarioCheckFailure.requireEqual(
                delete.convert(delete.bounds, to: nil),
                place,
                "where Delete workspace after merge is"
            )
            try UIProbe.requireWhole(try s.ui.button("Merge", in: window, inside: dialog), "Merge")
        }
        await s.shot("merge-all-commits-whole-screen", of: window)

        try await cancelMerge(in: window, s: s)
        try await s.useSmallestWindow(window)

        let main = try await s.prepare("main changes \(conflicts) of the same files") {
            let changed = DiskProbe.numberedFiles(files, in: "src", version: "edited on main")
            let some = changed.keys.sorted().prefix(conflicts)
            try await s.disk.commit(
                "Rework the sources on main",
                writing: changed.filter { some.contains($0.key) },
                in: repo
            )
            return try await s.disk.hash(in: repo)
        }

        try await s.step("Click Merge into main…") {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            _ = try s.ui.button("Merge", in: window, inside: dialog)
        }

        try await s.step("Click Merge", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Merge", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Can’t merge cleanly", in: window)
            let lead =
                "main and \(name) changed the same lines in \(conflicts) files. Nothing was merged: main is untouched."
            _ = try s.ui.label(lead, in: window, inside: dialog)
            let ask = try s.ui.button("Ask ✻ claude to resolve", in: window, inside: dialog)
            try s.check(ask.isEnabled, "Ask claude to resolve enabled", got: "disabled")
        }
        await s.shot("conflict", of: window)

        try await s.step("Click Ask ✻ claude to resolve", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Can’t merge cleanly", in: window)
            try s.user.press(try s.ui.button("Ask ✻ claude to resolve", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Can’t merge cleanly", in: window) == nil, "the dialog closed", got: "still open")
            let tab = try s.found(project.activeTab, "an active tab")
            try s.check(
                tab.agentPane === pane,
                "the tab of \(name)'s claude in front",
                got: project.tabState.title(of: tab)
            )
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains("Merging \(workspace.branch ?? name) into main stops on conflicts"),
                "the task typed to claude",
                got: s.tail(screen)
            )
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), main, "main's HEAD")
            try ScenarioCheckFailure.requireEqual(try await s.disk.porcelainStatus(of: repo), "", "main's status")
        }
        await s.shot("asked-claude", of: window)
    }

    /// The oldest commit's subject in the Merge dialog, last in its list.
    private static func oldestCommit(in dialog: NSView, s: ScenarioContext) throws -> NSTextField {
        try s.found(
            UIProbe.subtree(dialog).compactMap { $0 as? NSTextField }.first { $0.stringValue == "Rework source 1" },
            "the commit “Rework source 1” listed"
        )
    }

    private static func cancelMerge(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Merge into", in: window) == nil, "Merge into closed", got: "still open")
        }
    }

    /// Fails unless the Changes panel shows its header, Uncommitted | vs main and its last line whole, the parts of the
    /// header and of the line side by side; returns the compare switch.
    private static func requirePanelFits(in window: NSWindow, s: ScenarioContext) throws -> ReviewCompareSwitch {
        let compare = try s.found(
            s.ui.views(in: window).compactMap { $0 as? ReviewCompareSwitch }.first(where: UIProbe.isOnScreen),
            "Uncommitted | vs main in the panel"
        )
        try UIProbe.requireWhole(compare, "Uncommitted | vs main")
        let chip = try s.ui.reviewTargetChip(in: window)
        try requireSideBySide(try s.found(chip.superview, "the panel's header"), last: nil, s: s)
        let button = try s.ui.finishButton(in: window)
        try UIProbe.requireWhole(button.more, "the ⌄ of the last line")
        try s.check(
            button.main.frame.width >= button.main.intrinsicContentSize.width - 0.5,
            "“\(button.main.title)” whole",
            got: "\(button.main.frame.width) of its \(button.main.intrinsicContentSize.width)"
        )
        try requireSideBySide(try s.found(button.superview, "the last line"), last: button, s: s)
        return compare
    }

    /// Fails unless each part of `row` is whole and ends before the next, `last` the last of them.
    private static func requireSideBySide(_ row: NSView, last: NSView?, s: ScenarioContext) throws {
        let shown = row.subviews.filter { !$0.isHidden && !$0.frame.isEmpty }.sorted { $0.frame.minX < $1.frame.minX }
        for view in shown { try UIProbe.requireWhole(view, UIProbe.name(of: view)) }
        for (left, right) in zip(shown, shown.dropFirst()) {
            // A text field keeps 2 points free at each end of its words.
            let slack = left is NSTextField ? 2.5 : 0.5
            try s.check(
                left.frame.maxX <= right.frame.minX + slack,
                "\(UIProbe.name(of: left)) ending before \(UIProbe.name(of: right))",
                got: "its right edge at \(left.frame.maxX), the next one starting at \(right.frame.minX)"
            )
        }
        if let last {
            try s.check(
                shown.last === last,
                "\(UIProbe.name(of: last)) last",
                got: shown.last.map(UIProbe.name(of:)) ?? "nothing"
            )
        }
    }
}
#endif
