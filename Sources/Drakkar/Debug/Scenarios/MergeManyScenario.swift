import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Merge of a big workspace, 50 commits over 40 files, from the smallest window.
///
/// Merge into main… fits with Merge whole, and still does once Show all lists every commit. Then main
/// changes 25 of the files too: Can't merge cleanly fits with Ask claude to resolve whole, which hands the
/// task to the workspace's claude in its tab and leaves main as it was.
enum MergeManyScenario {
    static let commits = 50
    static let files = 40
    static let conflicts = 25

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Review/ReviewDialogs.swift",
            "Sources/DrakkarUI/Review/ReviewDialogParts.swift",
            "Sources/DrakkarUI/Review/ReviewCoordinator.swift",
            "Sources/DrakkarUI/Review/ReviewView.swift",
            "Sources/DrakkarUI/Review/ReviewSidebar.swift",
            "Sources/DrakkarUI/Review/MergeMessageEditor.swift",
            "Sources/DrakkarState/Review/ReviewStore.swift",
            "Sources/DrakkarState/Review/ReviewStore+Finish.swift",
            "Sources/DrakkarState/Review/ReviewNaming.swift",
            "Sources/DrakkarState/Review/ReviewTypes.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
        ).adding(Scenarios.newWorkspace),
        summary:
            "A workspace with \(commits) commits over \(files) files in a 760×420 window: Merge into main… fits "
            + "with Merge whole, Show all keeps it so; with \(conflicts) files in conflict Can’t merge cleanly "
            + "fits, Ask claude to resolve sends the task to the workspace's claude in its tab, main untouched"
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

        try await s.step("Press ⌘3 (Review of the workspace)", within: .seconds(30)) {
            try s.user.press("3", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
        }
        await s.shot("review", of: window)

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

        let file = "src/file-01.txt"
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
            let label = try notesLabel(in: window, s: s)
            try s.check(!label.stringValue.contains("No notes yet"), "a note", got: label.stringValue)
            // With a note, Send and Copy and Clear want room too: Copy and Clear fold into ⋯.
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
            // The oldest commit, at the end of the list, is reached by scrolling the dialog.
            let oldest = try s.found(
                UIProbe.subtree(dialog).compactMap { $0 as? NSTextField }.first { $0.stringValue == "Rework source 1" },
                "the commit “Rework source 1” listed"
            )
            try UIProbe.revealWhole(oldest, "“Rework source 1”")
        }
        await s.shot("merge-all-commits", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Merge into", in: window) == nil, "Merge into closed", got: "still open")
        }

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
            try s.check(tab.agentPane === pane, "the tab of \(name)'s claude in front", got: project.title(of: tab))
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

    /// The notes label of Review's footer: `● No notes yet · …` or `● 1 note in 1 file`.
    private static func notesLabel(in window: NSWindow, s: ScenarioContext) throws -> NSTextField {
        try s.found(
            s.ui.views(in: window).compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("● ") },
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
