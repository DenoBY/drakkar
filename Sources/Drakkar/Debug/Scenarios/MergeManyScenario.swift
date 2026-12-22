#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Merge of a big workspace, 50 commits over 40 files, from the smallest window and one that fills the screen.
///
/// Review's header keeps Whole file / Changes / Final whole and fits its left before it, all of it whole in
/// the big window. Merge into main… fits with Merge whole, and still does once Show all lists every commit. In the big
/// window Show all grows the dialog only to half the window and the commits scroll in their own list while
/// the switches stay put. Then main changes 25 of the files too: Can't merge cleanly fits with Ask claude to
/// resolve whole, which hands the task to the workspace's claude in its tab and leaves main as it was.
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
            "Sources/DrakkarUI/Review/ReviewView.swift",
            "Sources/DrakkarUI/Review/ReviewFooter.swift",
            "Sources/DrakkarUI/Review/ReviewHeader.swift",
            "Sources/DrakkarUI/Review/ReviewHeaderFit.swift",
            "Sources/DrakkarUI/Review/ReviewSidebar.swift",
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
            "A workspace with \(commits) commits over \(files) files in a 860×420 window: the review header "
            + "fits before Whole file / Changes / Final, Merge into main… fits "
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
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .review, "the mode")
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
            // Merge into main… is on before Review has read the changes: the user waits for the files and
            // the diff, which Return goes into.
            _ = try s.ui.changedFileRow(file, in: window)
            _ = try s.ui.diffView(in: window)
        }
        await s.shot("review", of: window)

        try await s.step("Look at the header: its left gives way to Whole file / Changes / Final on the right") {
        } expect: {
            _ = try requireHeaderFits(in: window, s: s)
        }

        try await s.step("Look at the footer: the notes label gives way to the actions on the right") {
        } expect: {
            let label = try notesLabel(in: window, s: s)
            try s.check(
                label.toolTip == label.stringValue,
                "the whole text in the tooltip",
                got: "\(label.toolTip ?? "none")"
            )
            try requireFooterFits(in: window, s: s)
        }

        try await s.step("Click \(file) in CHANGED FILES, press Return twice: a note on the first line") {
            try s.user.press(try s.ui.changedFileRow(file, in: window))
            s.user.type("\n", in: window)
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.hasKeyboard, "the diff has the keyboard", got: "\(s.ui.focus(in: window)) has it")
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
            // With a note, Send and Copy and Clear want room too: Copy and Clear fold into ⋯ and the label
            // goes. The ⋯ shows only with a note.
            _ = try more(in: window, s: s)
            try requireFooterFits(in: window, s: s)
        }
        await s.shot("footer-with-a-note", of: window)

        try await s.step("Click ⋯ and Clear notes in its menu") {
            try s.user.press(try more(in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Copy as markdown", in: window)
            _ = try s.ui.menuItem("Clear notes", in: window)
        }
        try await s.step("Click Clear notes") {
            try s.user.press(try s.ui.menuItem("Clear notes", in: window))
        } expect: {
            let label = try notesLabel(in: window, s: s)
            try s.check(label.stringValue.contains("No notes yet"), "no notes", got: label.stringValue)
            try requireFooterFits(in: window, s: s)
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

        try await s.step("Look at the header in the window that fills the screen: all of it whole") {
        } expect: {
            let compare = try requireHeaderFits(in: window, s: s)
            try s.check(
                compare.frame.width >= compare.fittingSize.width - 0.5,
                "Uncommitted | vs main at its full width \(compare.fittingSize.width)",
                got: "\(compare.frame.width)"
            )
            let ahead = try s.found(
                s.ui.views(in: window).compactMap { $0 as? TextLabel }
                    .first { $0.stringValue.hasSuffix("ahead of main") && UIProbe.isOnScreen($0) },
                "“N commits ahead of main” in the header"
            )
            let link = try s.found(ahead.superview, "the link of “\(ahead.stringValue)”")
            try s.check(
                link.frame.width >= ahead.fittingWidth - 0.5,
                "“\(ahead.stringValue)” whole",
                got: "\(link.frame.width) of its \(ahead.fittingWidth)"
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

    /// The notes label of Review's footer: `● No notes yet · …` or `● 1 note in 1 file`.
    private static func notesLabel(in window: NSWindow, s: ScenarioContext) throws -> NSTextField {
        try s.found(
            s.ui.views(in: window).compactMap { $0 as? NSTextField }.first {
                // Not the status bar's `● 1 needs you`.
                $0.stringValue.hasPrefix("● ") && $0.stringValue.contains("note")
            },
            "the notes label of the footer",
            got: s.ui.summary(of: window)
        )
    }

    /// The ⋯ of the footer that holds Copy and Clear when they do not fit.
    private static func more(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        try s.found(
            s.ui.views(in: window).first { $0.accessibilityLabel() == "More note actions" },
            "the ⋯ of the notes",
            got: s.ui.buttonSummary(in: window)
        )
    }

    /// Fails unless Review's header shows Whole file / Changes / Final and Uncommitted | vs main whole, and
    /// each of its parts ends before the next, the view switch last; returns the compare switch.
    private static func requireHeaderFits(in window: NSWindow, s: ScenarioContext) throws -> ReviewCompareSwitch {
        // Other segmented controls live in the window too (Project | Changes): the view switch is the one
        // beside the compare switch.
        let compare = try s.found(
            s.ui.views(in: window).compactMap { $0 as? ReviewCompareSwitch }.first(where: UIProbe.isOnScreen),
            "Uncommitted | vs main in the header"
        )
        try UIProbe.requireWhole(compare, "Uncommitted | vs main")
        let header = try s.found(compare.superview, "the review header")
        let modes = try s.found(
            header.subviews.compactMap { $0 as? SegmentedControl }.first,
            "Whole file / Changes / Final in the header"
        )
        try UIProbe.requireWhole(modes, "Whole file / Changes / Final")
        for view in header.subviews where !view.isHidden {
            try s.check(
                UIProbe.isOnScreen(view),
                "\(UIProbe.name(of: view)) of the header inside it, or hidden",
                got: "at \(NSStringFromRect(view.frame)) in \(NSStringFromRect(header.bounds))"
            )
        }
        let shown = header.subviews.filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }
        for (left, right) in zip(shown, shown.dropFirst()) {
            try s.check(
                left.frame.maxX <= right.frame.minX + 0.5,
                "\(UIProbe.name(of: left)) ending before \(UIProbe.name(of: right))",
                got: "its right edge at \(left.frame.maxX), the next one starting at \(right.frame.minX)"
            )
        }
        try s.check(
            shown.last === modes,
            "Whole file / Changes / Final last in the header",
            got: shown.last.map(UIProbe.name(of:)) ?? "nothing"
        )
        return compare
    }

    /// Fails unless everything on the left of Review's footer ends before Delete workspace…, whole.
    private static func requireFooterFits(in window: NSWindow, s: ScenarioContext) throws {
        let delete = try s.ui.button("Delete workspace…", in: window)
        try UIProbe.requireWhole(delete, "Delete workspace…")
        let footer = try s.found(delete.superview, "the footer")
        let edge = delete.frame.minX
        for view in footer.subviews where !view.isHidden && view.frame.maxX <= delete.frame.maxX {
            guard view !== delete, view.frame.minX < edge else { continue }
            try s.check(
                view.frame.maxX <= edge,
                "\(UIProbe.name(of: view)) before Delete workspace…",
                got: "its right edge at \(view.frame.maxX), Delete at \(edge)"
            )
        }
    }
}
#endif
