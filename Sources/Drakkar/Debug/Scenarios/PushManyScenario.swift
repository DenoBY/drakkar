#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Push of 60 commits on a long branch name from a window that fills the screen and from the smallest one,
/// then Push rejected.
///
/// The long branch is cut in the middle in the dialog's title and in the title bar, whole in their tooltips.
/// In the big window the dialog opens at half the window's height with the commits in it, never growing to it
/// from an empty list, and the commits scroll. In the smallest
/// the dialog fits with Push whole and opens on All changes with every file in the tree, the edge between the
/// commits and the files keeps the width it is dragged to when Push opens again and a double click puts the
/// default back, the last commit is reached by scrolling, ↓ moves the selection and keeps it in sight, ⌘-click
/// adds a commit to it, a click on a folder or a file of the tree leaves ↓ with the commits, ⇧-click selects a
/// range, Collapse all and Expand all fold and open the tree, and Push sends them to the remote. Then a teammate
/// pushes 30 commits first: Push rejected fits and offers its actions, and its body scrolls to every one of
/// their commits and to how Update and push goes while the footer stays whole. Last, with a file changed, Update project opens at its full size with the
/// note on uncommitted changes in it, never growing by the note once the fetch is done.
enum PushManyScenario {
    static let outgoing = 60
    static let theirs = 30

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/PushDialogs.swift",
            "Sources/DrakkarState/App/AppPanels.swift",
            "Sources/DrakkarUI/Git/UpdateDialog.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarState/Git/GitActions.swift",
            "Sources/DrakkarState/Git/GitFlow.swift",
            "Sources/DrakkarState/Git/GitCommandProject.swift",
            "Sources/DrakkarUI/Git/GitViews.swift",
            "Sources/DrakkarUI/Review/ChangedFilesTree.swift",
            "Sources/DrakkarUI/Review/ChangedFilesTreeRows.swift",
            "Sources/DrakkarUI/Components/DividerHandle.swift",
            "Sources/DrakkarUI/Components/TreeControls.swift",
            "Sources/DrakkarState/Git/PushStore.swift",
            "Sources/DrakkarState/App/DialogOpening.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Remotes.swift",
        ).adding(Scenarios.hostGit),
        summary:
            "⇧⌘K with \(outgoing) commits on a long branch: in a window that fills the screen the dialog opens at "
            + "most half its height, not growing as the commits come, and they scroll; in a 860×420 window the "
            + "dialog fits, Push is whole, All changes shows every file in the tree, "
            + "the commits keep the width their edge is dragged to when Push opens again, a double click on it "
            + "puts the default back, "
            + "the last commit is reached by scrolling, ↓ moves the selection into sight, ⌘-click selects two, "
            + "after a click on a folder or a file of the tree ↓ still moves through the commits, ⇧-click selects "
            + "a range, Collapse all and Expand all fold and open the tree, Push sends them; "
            + "after a teammate's \(theirs) commits Push rejected fits with its actions and scrolls to all of them; "
            + "with a file changed, ⌥⌘T opens Update project at its full size with the note on it"
    ) { s in
        let branch = DiskProbe.longBranchName("push")
        let (repo, remote) = try await s.prepare(
            "Make shop on \(branch) with origin, then \(outgoing) commits not pushed"
        ) {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.git(["checkout", "-q", "-b", branch], in: repo)
            let remote = try await s.disk.addOrigin("origin.git", to: repo)
            try await s.disk.commitMany(outgoing, in: repo) { index in
                (subject(index), ["steps/step-\(index).txt": "step \(index)\n"])
            }
            return (repo, remote)
        }
        let window = try await s.openProject(repo)
        try await s.useWholeScreen(window)

        let resizes = DialogResizes(in: window)
        try await s.step("Press ⇧⌘K (Push…) in the window that fills the screen") {
            try s.user.press("K", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            _ = try s.ui.button("Push \(outgoing) commits", in: window, inside: dialog)
            // The commits fill it before it shows: it does not grow from the height of an empty list.
            try s.check(
                resizes.changes.isEmpty,
                "the dialog open at its full size",
                got: "resized \(resizes.changes.joined(separator: ", "))"
            )
            let half = try s.found(dialog.superview, "the dialog's host").bounds.height / 2
            try s.check(
                dialog.frame.height <= half,
                "the dialog at most \(Int(half)) tall, half the window",
                got: "\(Int(dialog.frame.height))"
            )
            try requireBranchCut(branch, in: dialog, window: window, s: s)
            // The oldest commit, last in the list, is out of sight until the commits are scrolled.
            try s.check(
                !UIProbe.isOnScreen(try commitSubject(1, in: dialog, s: s)),
                "“\(subject(1))” out of sight",
                got: "in sight"
            )
        }
        resizes.stop()
        await s.shot("push-whole-screen", of: window)

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.dialog("Push", in: window) == nil, "Push closed", got: "still open")
        }

        try await s.useSmallestWindow(window)
        // Newest first, as the list shows them.
        let hashes = try await s.disk.git(["rev-list", "-n", "\(outgoing)", "HEAD"], in: repo)
            .split(separator: "\n").map(String.init)

        try await s.step("Press ⇧⌘K (Push…)") {
            try s.user.press("K", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            let push = try s.ui.button("Push \(outgoing) commits", in: window, inside: dialog)
            try s.check(push.isEnabled, "Push enabled", got: "disabled")
            try s.check(
                s.ui.focus(in: window) == "CommitList",
                "the commits take the keyboard",
                got: s.ui.focus(in: window)
            )
            // All changes is selected: every file that goes to the remote is in the tree, each one added.
            try requireHeader("All changes", in: dialog, s: s)
            try requireHeader(plural(outgoing, "file"), in: dialog, s: s)
            let files = try fileRows(in: dialog, s: s).map(\.name)
            let expected = (1...outgoing).map { "steps/step-\($0).txt · added" }
            try ScenarioCheckFailure.requireEqual(files.sorted(), expected.sorted(), "the files in the tree")
            try requireBranchCut(branch, in: dialog, window: window, s: s)
        }
        await s.shot("push-open", of: window)

        let defaultWidth = try commitsColumn(in: try s.ui.requireDialog("Push", in: window), s: s).frame.width
        let draggedWidth = defaultWidth - edgeDrag
        try await s.step("Drag the edge between the commits and the files \(Int(edgeDrag)) to the left") {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try s.user.drag(at: try commitsEdge(in: dialog, s: s), by: NSSize(width: -edgeDrag, height: 0), in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            let width = try commitsColumn(in: dialog, s: s).frame.width
            try ScenarioCheckFailure.requireEqual(width, draggedWidth, "the width of the commits")
            let kept = s.app.store.panels.pushCommitsWidth
            try ScenarioCheckFailure.requireEqual(kept, Double(draggedWidth), "the width of the commits kept")
        }

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.dialog("Push", in: window) == nil, "Push closed", got: "still open")
        }

        try await s.step("Press ⇧⌘K again: the commits keep the width they were dragged to") {
            try s.user.press("K", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            let width = try commitsColumn(in: dialog, s: s).frame.width
            try ScenarioCheckFailure.requireEqual(width, draggedWidth, "the width of the commits")
            try requireCommitsKeyboard(in: window, s: s)
        }

        try await s.step("Double-click the edge between the commits and the files") {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try s.user.doubleClick(at: try commitsEdge(in: dialog, s: s), in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            let width = try commitsColumn(in: dialog, s: s).frame.width
            try ScenarioCheckFailure.requireEqual(width, defaultWidth, "the width of the commits")
            try s.check(s.app.store.panels.pushCommitsWidth == nil, "no width of the commits kept", got: "one kept")
            try requireCommitsKeyboard(in: window, s: s)
        }

        try await s.step("Scroll down the commits to the first one, “\(subject(1))”") {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try UIProbe.revealWhole(try commitSubject(1, in: dialog, s: s), "“\(subject(1))”")
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try UIProbe.requireWhole(try commitSubject(1, in: dialog, s: s), "“\(subject(1))”")
        }

        try await s.step("Press ↓") {
            s.user.pressInFocus(String(Arrow.down), [], in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try requireSelected(hashes[0], in: dialog, s: s)
            // The list was scrolled to its end: the selection brings its row back into sight.
            try UIProbe.requireWhole(try commitSubject(outgoing, in: dialog, s: s), "“\(subject(outgoing))”")
        }

        try await s.step("Press ↓ to the last commit") {
            for _ in 1..<outgoing { s.user.pressInFocus(String(Arrow.down), [], in: window) }
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try requireSelected(hashes[outgoing - 1], in: dialog, s: s)
            try UIProbe.requireWhole(try commitSubject(1, in: dialog, s: s), "“\(subject(1))”")
        }
        await s.shot("push-last-selected", of: window)

        try await s.step("⌘-click the second commit, “\(subject(outgoing - 1))”") {
            let dialog = try s.ui.requireDialog("Push", in: window)
            let row = try s.found(try commitSubject(outgoing - 1, in: dialog, s: s).superview, "the commit's row")
            try UIProbe.revealWhole(row, "the row “\(subject(outgoing - 1))”")
            try s.user.click(at: try UIProbe.emptySpot(of: row), modifiers: .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try requireHeader("2 commits", in: dialog, s: s)
            try requireHeader("2 files", in: dialog, s: s)
            try requireCommitsKeyboard(in: window, s: s)
        }
        await s.shot("push-two-selected", of: window)

        try await s.step("Click the folder steps in the files") {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try s.user.click(at: try UIProbe.spot(of: try treeRow("steps", in: dialog, s: s)), in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            let files = try fileRows(in: dialog, s: s).map(\.name)
            try s.check(files.isEmpty, "steps folded", got: files.joined(separator: ", "))
            try requireHeader("2 commits", in: dialog, s: s)
            try requireCommitsKeyboard(in: window, s: s)
        }

        try await s.step("Press ↓ after the click on the folder") {
            s.user.pressInFocus(String(Arrow.down), [], in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            // From the commit clicked last.
            try requireSelected(hashes[2], in: dialog, s: s)
            try requireCommitsKeyboard(in: window, s: s)
        }

        let file = "steps/step-\(outgoing - 2).txt"
        try await s.step("Click the file \(file) in the files") {
            let dialog = try s.ui.requireDialog("Push", in: window)
            let row = try treeRow("\(file) · added", in: dialog, s: s)
            try s.user.click(at: try UIProbe.spot(of: row), in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try requireSelected(hashes[2], in: dialog, s: s)
            try requireCommitsKeyboard(in: window, s: s)
        }

        try await s.step("Press ↓ after the click on the file") {
            s.user.pressInFocus(String(Arrow.down), [], in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try requireSelected(hashes[3], in: dialog, s: s)
            try requireCommitsKeyboard(in: window, s: s)
        }

        // From the fourth commit, where ↓ stepped to last, to the eighth.
        let range = 3...7
        let rangeFiles = range.map { "steps/step-\(outgoing - $0).txt · added" }.sorted()
        let last = outgoing - range.upperBound
        try await s.step("⇧-click “\(subject(last))” to select the commits from the one stepped to") {
            let dialog = try s.ui.requireDialog("Push", in: window)
            let row = try s.found(try commitSubject(last, in: dialog, s: s).superview, "the commit's row")
            try UIProbe.revealWhole(row, "the row “\(subject(last))”")
            try s.user.click(at: try UIProbe.emptySpot(of: row), modifiers: .shift, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try requireHeader(plural(range.count, "commit"), in: dialog, s: s)
            try requireHeader(plural(range.count, "file"), in: dialog, s: s)
            let files = try fileRows(in: dialog, s: s).map(\.name)
            try ScenarioCheckFailure.requireEqual(files.sorted(), rangeFiles, "the files in the tree")
            try requireCommitsKeyboard(in: window, s: s)
        }
        await s.shot("push-range-selected", of: window)

        try await s.step("Click Collapse all over the files") {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try s.user.press(try treeControl("Collapse all", in: dialog, s: s))
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            let files = try fileRows(in: dialog, s: s).map(\.name)
            try s.check(files.isEmpty, "every folder folded", got: files.joined(separator: ", "))
        }

        try await s.step("Click Expand all over the files") {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try s.user.press(try treeControl("Expand all", in: dialog, s: s))
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            let files = try fileRows(in: dialog, s: s).map(\.name)
            try ScenarioCheckFailure.requireEqual(files.sorted(), rangeFiles, "the files in the tree")
        }

        var pushed = false
        try await s.step("Click Push \(outgoing) commits", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try s.user.press(try s.ui.button("Push \(outgoing) commits", in: window, inside: dialog))
        } expect: {
            if !s.ui.labels("Pushed \(branch) to origin/\(branch)", in: window).isEmpty { pushed = true }
            try s.check(s.ui.dialog("Push", in: window) == nil, "Push closed", got: "still open")
            let tip = try await s.disk.git(["rev-parse", branch], in: remote)
            try ScenarioCheckFailure.requireEqual(tip, hashes[0], "the remote's \(branch)")
            try s.check(pushed, "the notice “Pushed \(branch) to origin/\(branch)”", got: "none")
        }

        let teammate = try await s.prepare("A teammate pushes \(theirs) commits to \(branch); shop commits 3 more") {
            let copy = try await s.disk.clone(remote, as: "teammate")
            try await s.disk.git(["checkout", "-q", branch], in: copy)
            try await s.disk.commitMany(theirs, in: copy) { index in
                (theirSubject(index), ["theirs/change-\(index).txt": "change \(index)\n"])
            }
            try await s.disk.git(["push", "-q", "origin", "HEAD"], in: copy)
            try await s.disk.commitMany(3, in: repo) { index in
                ("Receipt step \(index)", ["receipt/step-\(index).txt": "receipt \(index)\n"])
            }
            return try await s.disk.hash(in: copy)
        }

        try await s.step("Press ⇧⌘K (Push…)") {
            try s.user.press("K", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Push", in: window)
            let push = try s.ui.button("Push 3 commits", in: window, inside: dialog)
            try s.check(push.isEnabled, "Push enabled", got: "disabled")
        }

        try await s.step("Click Push 3 commits: the remote has the teammate's", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Push", in: window)
            try s.user.press(try s.ui.button("Push 3 commits", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Push rejected", in: window)
            let intro =
                "origin/\(branch) has \(theirs) new commits that \(branch) doesn’t have. Nothing was pushed."
            _ = try s.ui.label(intro, in: window, inside: dialog)
            for title in ["Update and push", "Update only", "Cancel"] {
                let button = try s.ui.button(title, in: window, inside: dialog)
                try s.check(button.isEnabled, "\(title) enabled", got: "disabled")
            }
        }
        await s.shot("push-rejected", of: window)

        try await s.step("Scroll Push rejected through the teammate's \(theirs) commits to how Update and push goes") {
            let dialog = try s.ui.requireDialog("Push rejected", in: window)
            for index in [1, theirs] {
                try UIProbe.revealWhole(try theirCommit(index, in: dialog, s: s), "“\(theirSubject(index))”")
            }
            try UIProbe.revealWhole(try updateHow(in: dialog, s: s), "how Update and push goes")
        } expect: {
            // requireDialog checks the footer is still whole with the body scrolled to its end.
            let dialog = try s.ui.requireDialog("Push rejected", in: window)
            let listed = (1...theirs).filter { index in
                UIProbe.subtree(dialog).contains { ($0 as? NSTextField)?.stringValue == theirSubject(index) }
            }
            try ScenarioCheckFailure.requireEqual(listed.count, theirs, "the teammate's commits listed")
            try UIProbe.requireWhole(try updateHow(in: dialog, s: s), "how Update and push goes")
        }
        await s.shot("push-rejected-scrolled", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Push rejected", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Push rejected", in: window) == nil, "Push rejected closed", got: "still open")
            let tip = try await s.disk.git(["rev-parse", branch], in: remote)
            try ScenarioCheckFailure.requireEqual(tip, teammate, "the remote's \(branch), the teammate's")
        }

        try await s.prepare("Change a file of shop without committing it") {
            try s.disk.write("receipt changed\n", to: "receipt/step-1.txt", in: repo)
        }
        let updateResizes = DialogResizes(in: window)
        try await s.step("Press ⌥⌘T (Update project…)") {
            try s.user.press("t", [.command, .option], in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Update project", in: window)
            let note =
                "Uncommitted changes in \(branch) (1 file) are stashed first and put back after if the update touches them."
            _ = try s.ui.label(note, in: window, inside: dialog)
            // ⌥⌘T fetches and reads before the window shows: the note is in from the start.
            try s.check(
                updateResizes.changes.isEmpty,
                "Update project open at its full size",
                got: "resized \(updateResizes.changes.joined(separator: ", "))"
            )
        }
        updateResizes.stop()
        await s.shot("update-open", of: window)

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.dialog("Update project", in: window) == nil, "Update project closed", got: "still open")
        }
    }

    /// How far the edge between the commits and the files is dragged: in the smallest window too the commits stay
    /// wider than their narrowest and leave the files wider than theirs.
    private static let edgeDrag: CGFloat = 60

    /// The subject of commit `index`, from 1, the oldest.
    static func subject(_ index: Int) -> String {
        "Checkout step \(index)"
    }

    /// The subject line of the row of commit `index`, whether scrolled into sight or not.
    private static func commitSubject(_ index: Int, in dialog: DialogView, s: ScenarioContext) throws -> NSTextField {
        try s.found(
            UIProbe.subtree(dialog).compactMap { $0 as? NSTextField }.first { $0.stringValue == subject(index) },
            "the row “\(subject(index))”"
        )
    }

    /// The subject of the teammate's commit `index`, from 1, the oldest.
    static func theirSubject(_ index: Int) -> String {
        "Teammate's change \(index)"
    }

    /// The subject of the teammate's commit `index` in Push rejected, whether scrolled into sight or not.
    private static func theirCommit(_ index: Int, in dialog: DialogView, s: ScenarioContext) throws -> NSTextField {
        try s.found(
            UIProbe.subtree(dialog).compactMap { $0 as? NSTextField }.first { $0.stringValue == theirSubject(index) },
            "the row “\(theirSubject(index))”"
        )
    }

    /// The hint of Push rejected under its update mode, last in the body: `Update and push merges …`.
    private static func updateHow(in dialog: DialogView, s: ScenarioContext) throws -> NSTextField {
        try s.found(
            UIProbe.subtree(dialog).compactMap { $0 as? NSTextField }.first {
                $0.stringValue.hasPrefix("Update and push ")
            },
            "how Update and push goes"
        )
    }

    /// Fails unless the long `branch` is cut in the middle in the dialog's title, clear of the target after it,
    /// and in the title bar's branch widget, each with the whole name in its tooltip.
    private static func requireBranchCut(
        _ branch: String,
        in dialog: DialogView,
        window: NSWindow,
        s: ScenarioContext
    ) throws {
        let title = try s.found(
            UIProbe.subtree(dialog).compactMap { $0 as? BranchTitle }.first,
            "the branch after the dialog's title"
        )
        let texts = title.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden && !$0.stringValue.isEmpty }
        for (index, text) in texts.enumerated() {
            for other in texts[(index + 1)...] where text.frame.insetBy(dx: 0.5, dy: 0.5).intersects(other.frame) {
                throw ScenarioCheckFailure(
                    expected: "“\(text.stringValue)” clear of “\(other.stringValue)” in the title",
                    actual: "one over the other: \(NSStringFromRect(text.frame)), \(NSStringFromRect(other.frame))"
                )
            }
        }
        try s.check(
            title.toolTip?.hasPrefix(branch) == true,
            "the whole branch in the title's tooltip",
            got: title.toolTip ?? "none"
        )
        let widget = try s.ui.titleBranch(in: window).button
        try UIProbe.requireWhole(widget, "the branch in the title bar")
        try s.check(
            widget.toolTip == branch || widget.toolTip?.hasPrefix(branch + "\n") == true,
            "the whole branch heading the title bar's tooltip",
            got: widget.toolTip ?? "none"
        )
    }

    /// Fails unless the files side shows the commit `hash`: its short hash heads them.
    private static func requireSelected(_ hash: String, in dialog: DialogView, s: ScenarioContext) throws {
        try requireHeader(GitText.short(hash), in: dialog, s: s)
    }

    /// Fails unless the header over the tree of files reads `text` among its parts.
    private static func requireHeader(_ text: String, in dialog: DialogView, s: ScenarioContext) throws {
        let texts = try filesHeader(in: dialog, s: s)
        try s.check(texts.contains(text), "“\(text)” over the files", got: texts.joined(separator: " · "))
    }

    /// The texts shown over the tree of files: `All changes`, `9c49719` or `2 commits`, the count of files
    /// and of lines.
    private static func filesHeader(in dialog: DialogView, s: ScenarioContext) throws -> [String] {
        let scroll = try s.found(try filesTree(in: dialog, s: s).enclosingScrollView, "the files' scroll view")
        let side = try s.found(scroll.superview, "the files' side")
        return UIProbe.subtree(side).compactMap { $0 as? NSTextField }
            .filter { !$0.isDescendant(of: scroll) && UIProbe.isOnScreen($0) && !$0.stringValue.isEmpty }
            .map(\.stringValue)
    }

    private static func filesTree(in dialog: DialogView, s: ScenarioContext) throws -> ChangedFilesTree {
        try s.found(UIProbe.subtree(dialog).compactMap { $0 as? ChangedFilesTree }.first, "the tree of files")
    }

    /// The rows of files in the tree, by what VoiceOver reads: `steps/step-1.txt · added`.
    private static func fileRows(in dialog: DialogView, s: ScenarioContext) throws -> [AccessibleElement] {
        let window = try s.found(dialog.window, "the window of Push")
        return s.ui.changedFileRows(in: window, inside: dialog).filter { $0.name.contains(" · ") }
    }

    /// The row of the tree VoiceOver reads as `label`: the folder's path, or `path · added` for a file.
    private static func treeRow(_ label: String, in dialog: DialogView, s: ScenarioContext) throws -> AccessibleElement
    {
        let window = try s.found(dialog.window, "the window of Push")
        let rows = s.ui.changedFileRows(in: window, inside: dialog)
        return try s.found(
            rows.first { $0.name == label },
            "the row “\(label)” in the tree",
            got: rows.map(\.name).joined(separator: " | ")
        )
    }

    /// The column of commits, left of the edge that drags it.
    private static func commitsColumn(in dialog: DialogView, s: ScenarioContext) throws -> NSView {
        let list = try s.found(
            UIProbe.subtree(dialog).first { String(describing: type(of: $0)) == "CommitList" },
            "the list of commits"
        )
        return try s.found(list.enclosingScrollView?.superview, "the column of commits")
    }

    /// The middle of the edge between the commits and the files, in the window.
    private static func commitsEdge(in dialog: DialogView, s: ScenarioContext) throws -> NSPoint {
        let edge = try s.found(
            UIProbe.subtree(dialog).compactMap { $0 as? DividerHandle }.first,
            "the edge between the commits and the files"
        )
        return edge.convert(NSPoint(x: edge.bounds.midX, y: edge.bounds.midY), to: nil)
    }

    /// The button over the files VoiceOver reads as `label`: `Expand all` or `Collapse all`.
    private static func treeControl(_ label: String, in dialog: DialogView, s: ScenarioContext) throws -> ChromeButton {
        try s.found(
            UIProbe.subtree(dialog).compactMap { $0 as? ChromeButton }.first { $0.accessibilityLabel() == label },
            "the “\(label)” button over the files"
        )
    }

    /// Fails unless the list of commits has the keyboard, so ↑ and ↓ move through the commits.
    private static func requireCommitsKeyboard(in window: NSWindow, s: ScenarioContext) throws {
        try s.check(
            s.ui.focus(in: window) == "CommitList",
            "the commits keep the keyboard",
            got: s.ui.focus(in: window)
        )
    }
}
#endif
