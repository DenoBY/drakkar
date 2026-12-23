#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Merge stops on conflicts and the user resolves them in Drakkar: Resolve myself merges main into the
/// workspace in its own folder and opens Conflicts; Accept main takes one file, Merge… merges the other in
/// three columns (»« All, then » and × on the conflict), Apply writes it, and Commit and merge into main
/// commits the merge in the workspace and merges it into main.
///
/// A second conflict closed halfway shows in the sidebar row and as a bar over Review with Merge grey;
/// Resolve… opens Conflicts again and Abort merge puts the workspace's branch back. A third, merged with
/// Rebase, stops commit by commit: Continue replays the next one, Continue and merge into main fast-forwards
/// main.
enum ResolveMyselfScenario {
    static let cart = "cart.txt"
    static let checkout = "checkout.txt"

    /// The lines both sides start from: step 1, step 5 and step 9 for the sides to change, three unchanged lines apart.
    static let base = [
        "# Checkout", "step 1: cart", "step 2: address", "step 3: shipping", "step 4: payment",
        "step 5: review", "step 6: confirm", "step 7: receipt", "step 8: email", "step 9: done",
    ]

    /// The checkout with the lines at the indexes of `changes` replaced.
    static func lines(_ changes: [Int: String]) -> String {
        base.enumerated().map { changes[$0.offset] ?? $0.element }.joined(separator: "\n") + "\n"
    }

    /// The workspace changes step 1 alone and step 5 as main does: one change of its own, one conflict.
    static let workspaceCheckout = lines([1: "step 1: cart with coupons", 5: "step 5: review the order"])
    /// Main changes step 5 and step 9 alone.
    static let mainCheckout = lines([5: "step 5: review and pay", 9: "step 9: thanks"])
    /// »« All takes step 1 and step 9, » the workspace's step 5, × leaves main's out.
    static let mergedCheckout = lines([
        1: "step 1: cart with coupons", 5: "step 5: review the order", 9: "step 9: thanks",
    ])

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Review/ConflictDialog.swift",
            "Sources/DrakkarUI/Review/ConflictsDialog.swift",
            "Sources/DrakkarUI/Review/ConflictsTable.swift",
            "Sources/DrakkarUI/Review/ReviewDiffTabView.swift",
            "Sources/DrakkarUI/Review/ReviewFooter.swift",
            "Sources/DrakkarUI/Review/ReviewDialogs.swift",
            "Sources/DrakkarUI/Review/ReviewCoordinator.swift",
            "Sources/DrakkarUI/Review/ReviewMetrics.swift",
            "Sources/DrakkarUI/Files/MergeEditor.swift",
            "Sources/DrakkarUI/Files/MergeEditorBody.swift",
            "Sources/DrakkarUI/Files/MergeEditorCanvas.swift",
            "Sources/DrakkarUI/Files/MergeEditorCanvas+Drawing.swift",
            "Sources/DrakkarUI/Files/MergeEditorToolbar.swift",
            "Sources/DrakkarUI/Files/MergeEditorHeader.swift",
            "Sources/DrakkarState/Files/MergeEditorModel+Ribbons.swift",
            "Sources/DrakkarState/Files/SharedEnds.swift",
            "Sources/DrakkarUI/Files/MergeEditorLayout.swift",
            "Sources/DrakkarUI/Files/MergeControls.swift",
            "Sources/DrakkarUI/Git/OperationBar.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
            "Sources/DrakkarUI/Components/DialogResizing.swift",
            "Sources/DrakkarState/Review/Conflicts/ReviewConflicts+Resolve.swift",
            "Sources/DrakkarState/Review/Conflicts/ReviewConflicts+Actions.swift",
            "Sources/DrakkarState/Review/ConflictsTypes.swift",
            "Sources/DrakkarState/Review/ReviewStore+Finish.swift",
            "Sources/DrakkarState/Review/Finish/ReviewFinish+Merge.swift",
            "Sources/DrakkarHost/Workspaces/EngineRemovals+Merge.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger+Checks.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger+Run.swift",
            "Sources/DrakkarProtocol/Workspaces/WorkspaceMerge.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceMerge.swift",
            "Sources/DrakkarState/Review/ReviewStore.swift",
            "Sources/DrakkarState/Review/ReviewTypes.swift",
            "Sources/DrakkarState/Review/FinishAvailability.swift",
            "Sources/DrakkarState/Review/MergeTarget.swift",
            "Sources/DrakkarState/Files/MergeEditorModel.swift",
            "Sources/DrakkarModel/Text/ThreeWayMerge.swift",
            "Sources/DrakkarState/Git/AskFirst.swift",
            "Sources/DrakkarState/Git/OperationText.swift",
            "Sources/DrakkarState/Project/Git/ProjectGitState+Operation.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Resolve.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Operation.swift",
            "Sources/DrakkarHost/Git/OperationCache.swift",
            "Sources/DrakkarHost/Git/WorkTreeFile.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Merge.swift",
            "Sources/Drakkar/Debug/Scenarios/MergeToolScenario.swift",
            "Sources/Drakkar/Debug/Scenarios/ConflictChoicesScenario.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "Can’t merge cleanly offers Resolve myself: Conflicts lists both files, Accept main takes one, Merge… "
            + "»« All, » and × on the conflict, Apply, Commit and merge into main: a merge commit on main; a second "
            + "conflict closed halfway reads merging · 1 conflict in the sidebar and in the panel's last line, Merge grey "
            + "in the row's menu, Resolve… and Abort merge put the branch back; Rebase stops at commit 1 of 2 and 2 of 2, Continue, "
            + "Continue and merge into main fast-forwards main"
    ) { s in
        let repo = try await s.prepare("Make shop on main with \(cart) and \(checkout)") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit(
                "Add the checkout",
                writing: [cart: "items: 0\n", checkout: lines([:])],
                in: repo
            )
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let (workspace, pane) = try await MergeToolScenario.claudeInNewWorkspace(
            window: window,
            project: project,
            s: s
        )
        try await s.prepare("claude in \(workspace.name) starts and waits (SessionStart)") {
            let session = try s.found(pane.sessionID, "the session Drakkar started claude with")
            s.app.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
        }
        let main = try await s.prepare("claude commits both files in \(workspace.name); main changes the same lines") {
            try await s.disk.commit(
                "Coupons",
                writing: [cart: "items: 1\n", checkout: workspaceCheckout],
                in: workspace.path
            )
            try await s.disk.commit("Pay on review", writing: [cart: "items: 2\n", checkout: mainCheckout], in: repo)
            return try await s.disk.hash(in: repo)
        }

        try await s.step("Press ⌘4 (Review of the workspace)", within: .seconds(30)) {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            try s.check(!pane.displayStatus.isBusy, "claude idle", got: "\(pane.displayStatus)")
            // On once Review has read the commit the workspace is ahead with.
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
        }
        try await resolveAndMerge(workspace, repo: repo, main: main, window: window, s: s)
        try await abortHalfway(workspace, repo: repo, window: window, s: s)
        try await rebaseAndMerge(workspace, repo: repo, window: window, s: s)
    }

    // MARK: - Merge

    /// Merge stops on both files; Resolve myself, Accept main on the cart, Merge… on the checkout, Apply,
    /// Commit and merge into main.
    private static func resolveAndMerge(
        _ workspace: WorkspaceModel,
        repo: URL,
        main: String,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let name = workspace.name
        let branch = try s.found(workspace.branch, "the workspace's branch")
        try await mergeUntilConflict(files: 2, rebase: false, workspace: workspace, window: window, s: s)
        await s.shot("cant-merge-cleanly", of: window)

        try await s.step("Click Resolve myself", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Can’t merge cleanly", in: window)
            try s.user.press(try s.ui.button("Resolve myself", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            _ = try s.ui.label(
                "Merging main into \(name) inside its workspace. main stays untouched until Commit and merge.",
                in: window,
                inside: dialog
            )
            for path in [cart, checkout] { _ = try ConflictChoicesScenario.conflictRow(path, in: dialog, s: s) }
            _ = try s.ui.label(
                "2 files with conflicts. Double-click opens Merge…; ⌘-click and ⇧-click select several.",
                in: window,
                inside: dialog
            )
            _ = try s.ui.button("Abort merge", in: window, inside: dialog)
            try s.check(
                (try? s.ui.button("Commit and merge into main", in: window, inside: dialog)) == nil,
                "no Commit and merge while files are left",
                got: "shown"
            )
            try s.check(try await s.disk.hasGitPath("MERGE_HEAD", in: workspace.path), "MERGE_HEAD", got: "none")
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), main, "main's HEAD")
            try ScenarioCheckFailure.requireEqual(try await s.disk.porcelainStatus(of: repo), "", "main's status")
        }
        await s.shot("conflicts", of: window)

        try await s.step("Click \(cart), then Accept main") {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            let row = try ConflictChoicesScenario.conflictRow(cart, in: dialog, s: s)
            try s.user.click(at: try UIProbe.emptySpot(of: row), in: window)
            try s.user.press(try s.ui.button("Accept main", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.check(rowsOf(dialog).map(\.path) == [checkout], "only \(checkout) left", got: "\(rowsOf(dialog))")
            _ = try s.ui.label(
                "1 file with conflicts · 1 resolved. Double-click opens Merge…; ⌘-click and ⇧-click select several.",
                in: window,
                inside: dialog
            )
            try ScenarioCheckFailure.requireEqual(try s.disk.read(cart, in: workspace.path), "items: 2\n", cart)
        }

        try await s.step("Double-click \(checkout)", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            let row = try ConflictChoicesScenario.conflictRow(checkout, in: dialog, s: s)
            try s.user.doubleClick(at: try UIProbe.emptySpot(of: row), in: window)
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(checkout)", in: window)
            _ = try s.ui.label("3 changes · 1 conflict", in: window, inside: editor)
            for title in ["Accept left", "Accept right", "Cancel", "Apply"] {
                _ = try s.ui.button(title, in: window, inside: editor)
            }
            // The result starts from the version both sides changed.
            try ScenarioCheckFailure.requireEqual(
                try s.ui.mergeResult(in: editor),
                String(lines([:]).dropLast()),
                "the Result"
            )
        }
        await s.shot("merge-editor", of: window)

        var take: NSView?
        try await s.step("Click »« All") {
            let editor = try s.ui.requireDialog("Merge \(checkout)", in: window)
            try s.user.press(try control("»« All", in: editor, s: s))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(checkout)", in: window)
            _ = try s.ui.label("1 conflict left", in: window, inside: editor)
            let text = try s.ui.mergeResult(in: editor)
            try s.check(
                text.contains("step 1: cart with coupons") && text.contains("step 9: thanks")
                    && text.contains("step 5: review\n"),
                "both sides' own changes in the Result, the conflict as before",
                got: text
            )
            // The gutters are made anew on each change and laid out on the next pass.
            let takes = UIProbe.subtree(editor).filter { view in
                view is NSControl && UIProbe.isOnScreen(view) && view.accessibilityLabel() == "Accept into Result"
            }
            try s.check(takes.count == 2, "» and « of the conflict laid out", got: "\(takes.count) of them")
            // The left gutter's » comes first; the right gutter's « of the same conflict after it.
            take = takes.min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        }

        var ignore: NSView?
        try await s.step("Click » of the conflict") {
            try s.user.press(try s.found(take, "» of the conflict"))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(checkout)", in: window)
            _ = try s.ui.label("1 conflict left", in: window, inside: editor)
            ignore = try s.ui.mergeRightSideWaiting(in: editor)
            try ScenarioCheckFailure.requireEqual(
                try s.ui.mergeResult(in: editor),
                String(mergedCheckout.dropLast()),
                "the Result"
            )
        }

        try await s.step("Click × of the conflict's right side") {
            try s.user.press(try s.found(ignore, "× of the conflict's right side"))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(checkout)", in: window)
            _ = try s.ui.label("All changes resolved", in: window, inside: editor)
            try ScenarioCheckFailure.requireEqual(
                try s.ui.mergeResult(in: editor),
                String(mergedCheckout.dropLast()),
                "the Result"
            )
        }

        try await s.step("Click Apply", within: .seconds(30)) {
            let editor = try s.ui.requireDialog("Merge \(checkout)", in: window)
            try s.user.press(try s.ui.button("Apply", in: window, inside: editor))
        } expect: {
            try s.check(s.ui.dialog("Merge \(checkout)", in: window) == nil, "Merge… closed", got: "still open")
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            _ = try s.ui.label("All 2 files resolved. main is still untouched.", in: window, inside: dialog)
            _ = try s.ui.label("main’s", in: window, inside: dialog)
            _ = try s.ui.label("merged", in: window, inside: dialog)
            let finish = try s.ui.button("Commit and merge into main", in: window, inside: dialog)
            try s.check(finish.isEnabled, "Commit and merge into main enabled", got: "disabled")
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(checkout, in: workspace.path),
                mergedCheckout,
                "the workspace's \(checkout)"
            )
            let unmerged = try await s.disk.git(["diff", "--name-only", "--diff-filter=U"], in: workspace.path)
            try ScenarioCheckFailure.requireEqual(unmerged, "", "the files git still waits on")
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), main, "main's HEAD")
        }
        await s.shot("all-resolved", of: window)

        try await s.step("Click Commit and merge into main", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.user.press(try s.ui.button("Commit and merge into main", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Conflicts", in: window) == nil, "Conflicts closed", got: "still open")
            let parents = try await s.disk.parents(in: repo)
            try s.check(parents.count == 2 && parents.first == main, "a merge commit on main", got: "\(parents)")
            let merged = try s.found(parents.last, "the merged commit")
            let subject = try await s.disk.git(["log", "-1", "--format=%s", merged], in: repo)
            try ScenarioCheckFailure.requireEqual(
                subject,
                "Merge branch 'main' into \(branch)",
                "the workspace's merge commit"
            )
            try ScenarioCheckFailure.requireEqual(try s.disk.read(cart, in: repo), "items: 2\n", "main's \(cart)")
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(checkout, in: repo),
                mergedCheckout,
                "main's \(checkout)"
            )
            try s.check(!(try await s.disk.hasGitPath("MERGE_HEAD", in: workspace.path)), "no MERGE_HEAD", got: "there")
            try s.check(s.disk.exists(workspace.path), "the workspace kept", got: "deleted")
        }
        await s.shot("merged", of: window)
    }

    // MARK: - Abort

    /// A second conflict: Resolve myself, Close; the sidebar row, the last line of the Changes panel and a grey Merge in
    /// the row's menu tell it; Resolve… opens Conflicts again and Abort merge in the line's menu puts the branch back.
    private static func abortHalfway(
        _ workspace: WorkspaceModel,
        repo: URL,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let name = workspace.name
        let (before, main) = try await s.prepare("claude commits \(cart) in \(name) again; main changes it too") {
            try await s.disk.commit("Cart rules", writing: [cart: "items: 3\n"], in: workspace.path)
            try await s.disk.commit("Cart limits", writing: [cart: "items: 4\n"], in: repo)
            return (try await s.disk.hash(in: workspace.path), try await s.disk.hash(in: repo))
        }
        try await s.step("Look at Review: Merge into main… on again", within: .seconds(30)) {
        } expect: {
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
        }
        try await mergeUntilConflict(files: 1, rebase: false, workspace: workspace, window: window, s: s)
        try await s.step("Click Resolve myself", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Can’t merge cleanly", in: window)
            try s.user.press(try s.ui.button("Resolve myself", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.check(rowsOf(dialog).map(\.path) == [cart], "\(cart) to resolve", got: "\(rowsOf(dialog))")
        }

        try await s.step("Click Close", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.user.press(try s.ui.button("Close", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Conflicts", in: window) == nil, "Conflicts closed", got: "still open")
            try requireStopped(in: window, s: s)
            try s.check(try await s.disk.hasGitPath("MERGE_HEAD", in: workspace.path), "MERGE_HEAD", got: "none")
        }
        await s.shot("stopped", of: window)

        let project = try s.ui.project(at: repo)
        try await s.step("Right-click the \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            let row = try s.ui.workspaceRow(name, in: window)
            _ = try s.ui.label("merging · 1 conflict", in: window, inside: row)
            let merge = try s.ui.menuItem("Merge into main…", in: window)
            try s.check(!merge.isAccessibilityEnabled(), "Merge into main… grey", got: "enabled")
            try ScenarioCheckFailure.requireEqual(merge.toolTip, "Finish or abort the merge of main first", "why")
        }
        await s.shot("stopped-row", of: window)
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.menuTitles(in: window).isEmpty, "the menu closed", got: "still open")
        }

        try await s.step("Click Resolve… in the panel's last line", within: .seconds(30)) {
            try s.user.press(try s.ui.finishButton(in: window).main)
        } expect: {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.check(rowsOf(dialog).map(\.path) == [cart], "\(cart) to resolve", got: "\(rowsOf(dialog))")
            _ = try s.ui.button("Abort merge", in: window, inside: dialog)
        }
        try await s.step("Click Close again") {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.user.press(try s.ui.button("Close", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Conflicts", in: window) == nil, "Conflicts closed", got: "still open")
            try requireStopped(in: window, s: s)
        }
        try await s.step("Click ⌄ beside Resolve…") {
            try s.user.press(try s.ui.finishButton(in: window).more)
        } expect: {
            let titles = s.ui.menuTitles(in: window)
            try ScenarioCheckFailure.requireEqual(titles, ["Abort merge", "Delete workspace…"], "the line's menu")
        }
        await s.shot("stopped-menu", of: window)

        try await s.step("Click Abort merge", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Abort merge", in: window))
        } expect: {
            // Nothing was resolved yet: Abort asks nothing.
            try s.check(s.ui.dialog("Abort the merge?", in: window) == nil, "no question", got: "one")
            try s.check(!(try await s.disk.hasGitPath("MERGE_HEAD", in: workspace.path)), "no MERGE_HEAD", got: "there")
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: workspace.path), before, "the branch")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(cart, in: workspace.path), "items: 3\n", cart)
            let status = try await s.disk.porcelainStatus(of: workspace.path)
            try s.check(status.isEmpty, "the workspace clean", got: status)
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), main, "main's HEAD")
            let note = project.rowNote(for: workspace)
            try s.check(!note.hasPrefix("merging"), "the sidebar row without merging", got: note)
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
        }
    }

    // MARK: - Rebase

    /// A third conflict merged with Rebase: Conflicts stops at each commit; Accept, Continue, Accept,
    /// Continue and merge into main fast-forwards main.
    private static func rebaseAndMerge(
        _ workspace: WorkspaceModel,
        repo: URL,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let name = workspace.name
        let branch = try s.found(workspace.branch, "the workspace's branch")
        let step3 = (workspace: "step 3: shipping by courier", main: "step 3: shipping by post")
        try await s.prepare("claude commits \(checkout) in \(name); main changes the same line") {
            try await s.disk.commit(
                "Courier",
                writing: [checkout: mergedCheckout.replacingOccurrences(of: base[3], with: step3.workspace)],
                in: workspace.path
            )
            try await s.disk.commit(
                "Post",
                writing: [checkout: mergedCheckout.replacingOccurrences(of: base[3], with: step3.main)],
                in: repo
            )
        }
        try await mergeUntilConflict(files: 2, rebase: true, workspace: workspace, window: window, s: s)

        try await s.step("Click Resolve myself", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Can’t merge cleanly", in: window)
            try s.user.press(try s.ui.button("Resolve myself", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try requireStop(1, of: 2, subject: "Cart rules", in: dialog, s: s)
            try s.check(rowsOf(dialog).map(\.path) == [cart], "\(cart) to resolve", got: "\(rowsOf(dialog))")
            let proceed = try s.ui.button("Continue", in: window, inside: dialog)
            try s.check(!proceed.isEnabled, "Continue grey while \(cart) waits", got: "enabled")
            _ = try s.ui.button("Abort rebase", in: window, inside: dialog)
            _ = try s.ui.button("Skip commit", in: window, inside: dialog)
            try s.check(try await s.disk.hasGitPath("rebase-merge", in: workspace.path), "rebase-merge", got: "none")
        }
        await s.shot("rebase-stop", of: window)

        try await s.step("Click Accept \(name)") {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.user.press(try s.ui.button("Accept \(name)", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            _ = try s.ui.label("No conflicts left in this commit.", in: window, inside: dialog)
            let proceed = try s.ui.button("Continue", in: window, inside: dialog)
            try s.check(proceed.isEnabled, "Continue enabled", got: "grey")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(cart, in: workspace.path), "items: 3\n", cart)
        }

        try await s.step("Click Continue", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.user.press(try s.ui.button("Continue", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try requireStop(2, of: 2, subject: "Courier", in: dialog, s: s)
            try s.check(rowsOf(dialog).map(\.path) == [checkout], "\(checkout) to resolve", got: "\(rowsOf(dialog))")
            let finish = try s.ui.button("Continue and merge into main", in: window, inside: dialog)
            try s.check(!finish.isEnabled, "Continue and merge grey while \(checkout) waits", got: "enabled")
        }

        try await s.step("Click Accept main") {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.user.press(try s.ui.button("Accept main", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            let finish = try s.ui.button("Continue and merge into main", in: window, inside: dialog)
            try s.check(finish.isEnabled, "Continue and merge into main enabled", got: "grey")
        }

        try await s.step("Click Continue and merge into main", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.user.press(try s.ui.button("Continue and merge into main", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Conflicts", in: window) == nil, "Conflicts closed", got: "still open")
            try s.check(!(try await s.disk.hasGitPath("rebase-merge", in: workspace.path)), "no rebase", got: "there")
            try ScenarioCheckFailure.requireEqual(try await s.disk.currentBranch(of: workspace.path), branch, "branch")
            let head = try await s.disk.hash(in: workspace.path)
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), head, "main fast-forwarded")
            let parents = try await s.disk.parents(in: repo)
            try s.check(parents.count == 1, "no merge commit on main", got: "\(parents.count) parents")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(cart, in: repo), "items: 3\n", "main's \(cart)")
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(checkout, in: repo),
                mergedCheckout.replacingOccurrences(of: base[3], with: step3.main),
                "main's \(checkout)"
            )
        }
        await s.shot("rebased", of: window)
    }

    // MARK: - Helpers

    /// Fails unless the last line of the Changes panel says the merge waits, with Resolve… and no Merge.
    private static func requireStopped(in window: NSWindow, s: ScenarioContext) throws {
        let line = try s.ui.finishLine(in: window)
        try ScenarioCheckFailure.requireEqual(line.text, "Merging · 1 conflict", "the words of the panel's last line")
        let sentence = "Merge of main in progress · 1 file with conflicts"
        try ScenarioCheckFailure.requireEqual(line.hint, sentence, "its tooltip")
        let button = try s.ui.finishButton(in: window)
        try ScenarioCheckFailure.requireEqual(button.main.title, "Resolve…", "its button")
        try s.check(button.main.isEnabled, "Resolve… enabled", got: "disabled")
    }

    /// Merge into main…, Rebase when `rebase`, then Merge or Rebase and merge: Can't merge cleanly with
    /// `files` files, what Resolve myself does and its button, without Open in editor.
    private static func mergeUntilConflict(
        files: Int,
        rebase: Bool,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click Merge into main…") {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            _ = try s.ui.button(rebase ? "Rebase" : "Merge", in: window, inside: dialog)
        }
        let run = rebase ? "Rebase and merge" : "Merge"
        let name = workspace.name
        let resolve =
            rebase
            ? "Drakkar rebases \(name) onto main in the workspace and opens Conflicts, commit by commit."
            : "Drakkar starts that merge in the workspace and opens Conflicts, file by file."
        let note =
            "Ask ✻ claude: it brings main into \(name) inside its workspace and resolves the conflicts there. "
            + "Resolve myself: \(resolve) Either way main stays untouched until Merge into main."
        if rebase {
            try await s.step("Click Rebase") {
                let dialog = try s.ui.requireDialog("Merge into", in: window)
                try s.user.press(try s.ui.button("Rebase", in: window, inside: dialog))
            } expect: {
                let dialog = try s.ui.requireDialog("Merge into", in: window)
                let button = try s.ui.button(run, in: window, inside: dialog)
                try s.check(button.isEnabled, "\(run) enabled", got: "disabled")
            }
        }
        try await s.step("Click \(run)", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button(run, in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Can’t merge cleanly", in: window)
            let count = plural(files, "file")
            _ = try s.ui.label(
                "main and \(workspace.name) changed the same lines in \(count). Nothing was merged: main is untouched.",
                in: window,
                inside: dialog
            )
            _ = try s.ui.label(note, in: window, inside: dialog)
            let resolve = try s.ui.button("Resolve myself", in: window, inside: dialog)
            try s.check(resolve.isEnabled, "Resolve myself enabled", got: "disabled")
            _ = try s.ui.button("Ask ✻ claude to resolve", in: window, inside: dialog)
            try s.check(
                (try? s.ui.button("Open in editor", in: window, inside: dialog)) == nil,
                "no Open in editor",
                got: "shown"
            )
        }
    }

    private static func rowsOf(_ dialog: NSView) -> [(path: String, row: NSView)] {
        ConflictChoicesScenario.rowsOf(dialog)
    }

    /// The control VoiceOver calls `label` in `dialog`, such as `»« All` of Merge…'s toolbar.
    private static func control(_ label: String, in dialog: NSView, s: ScenarioContext) throws -> NSView {
        let found = UIProbe.subtree(dialog).first { view in
            view is NSControl && UIProbe.isOnScreen(view) && view.accessibilityLabel() == label
        }
        return try s.found(found, "“\(label)” in \(UIProbe.name(of: dialog))")
    }

    /// Fails unless the strip of Conflicts reads that the rebase stopped at commit `step` of `total`, on the
    /// commit `subject`.
    private static func requireStop(
        _ step: Int,
        of total: Int,
        subject: String,
        in dialog: NSView,
        s: ScenarioContext
    ) throws {
        let strips = UIProbe.subtree(dialog).compactMap { $0 as? NSTextField }.map(\.stringValue)
            .filter { $0.hasPrefix("Rebasing ") }
        let strip = try s.found(strips.first, "the rebase strip", got: "none")
        try s.check(
            strip.contains(" onto main · commit \(step) of \(total) · ") && strip.hasSuffix(" \(subject)"),
            "Rebasing … onto main · commit \(step) of \(total) · … \(subject)",
            got: strip
        )
    }
}
#endif
