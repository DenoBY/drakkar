#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// A merge stopped on a conflict: `main · merging` in the title bar, the yellow bar in the Git log with Continue grey while the conflict
/// stays; Abort merge asks, saying so when git cannot count the changes since the stop, and puts main back; a second
/// merge resolved and staged goes on with Continue.
///
/// A third one opens Merge… from the bar over the file in Files, where Cancel writes nothing, and from Resolve… in
/// Commit, where » and Apply resolve and stage the file and Continue commits the merge.
///
/// Drakkar starts no merge that conflicts (Merge and Update project stop before), so git starts it.
enum MergeInProgressScenario {
    static let file = "README.md"
    static let conflicted = "Merge of topic in progress · 1 file with conflicts"
    static let resolved = "Merge of topic in progress · conflicts resolved"
    static let staged = "Merge of topic in progress"
    static let hotfix = "# shop from hotfix\n"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/OperationBar.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarState/Git/GitLogPanelState.swift",
            "Sources/DrakkarState/Git/AskFirst.swift",
            "Sources/DrakkarUI/Git/GitLogTable.swift",
            "Sources/DrakkarUI/Git/GitLogFilters.swift",
            "Sources/DrakkarUI/Git/SearchBox.swift",
            "Sources/DrakkarUI/Window/GitLogSlot.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
            "Sources/DrakkarState/Git/OperationText.swift",
            "Sources/DrakkarState/Git/GitLogStore.swift",
            "Sources/DrakkarState/Git/GitScreenServices.swift",
            "Sources/DrakkarState/Project/Git/ProjectGitState+Operation.swift",
            "Sources/DrakkarUI/Git/CommitDialog.swift",
            "Sources/DrakkarUI/Review/CheckTree.swift",
            "Sources/DrakkarUI/Files/ConflictBars.swift",
            "Sources/DrakkarUI/Files/FilesWorkArea.swift",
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
            "Sources/DrakkarState/Files/FilesStore+Conflicts.swift",
            "Sources/DrakkarState/Files/ConflictMerge.swift",
            "Sources/DrakkarState/Files/MergeEditorModel.swift",
            "Sources/DrakkarState/Git/CommitStore.swift",
        ),
        summary:
            "A merge stopped on a conflict: main · merging, the bar, Abort merge (its question says when the changes since "
            + "the stop could not be counted); then resolved and Continue; "
            + "Merge… over the file in Files, Cancel writes nothing; Resolve… in Commit opens Merge…, » and × of the "
            + "other side, Apply stages the file, Continue commits the merge"
    ) { s in
        let repo = try await s.prepare("Make shop with branches main, topic and hotfix that change one line apart") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.git(["switch", "-q", "-c", "hotfix"], in: repo)
            try await s.disk.commit("Hotfix title", writing: [file: hotfix], in: repo)
            try await s.disk.git(["switch", "-q", "main"], in: repo)
            try await s.disk.git(["switch", "-q", "-c", "topic"], in: repo)
            try await s.disk.commit("Topic title", writing: [file: "# shop from topic\n"], in: repo)
            try await s.disk.git(["switch", "-q", "main"], in: repo)
            try await s.disk.commit("Main title", writing: [file: "# shop from main\n"], in: repo)
            return repo
        }
        let before = try await s.prepare("Start git merge topic on main; it stops on \(file)") {
            let head = try await s.disk.hash(in: repo)
            try await s.disk.stopOnConflict(["merge", "topic"], leaving: "MERGE_HEAD", in: repo)
            return head
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Look at the branch in the title bar") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.titleBranch(in: window).text,
                "main · merging",
                "the title bar"
            )
        }

        try await s.step("Press ⌘9 (Git Log)") {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(project.viewState.isGitLogOpen, "the Git log open", got: "closed")
            try requireBar(conflicted, continueEnabled: false, in: window, s: s)
        }
        await s.shot("merge-bar", of: window)

        let index = repo.appending(path: ".git/index", directoryHint: .notDirectory).path(percentEncoded: false)
        try await s.prepare("Make the index unreadable: git cannot count the changes since the stop") {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: index)
        }
        try await s.step("Click Abort merge while git cannot read the index") {
            let bar = try s.ui.requireOperationBar(conflicted, in: window)
            try s.user.press(try s.ui.button("Abort merge", in: window, inside: bar))
        } expect: {
            let dialog = try s.ui.requireDialog("Abort the merge?", in: window)
            _ = try s.ui.label(
                "Resolutions in 1 file are lost. Files changed since the stop could not be counted; they may be lost "
                    + "too.",
                in: window,
                inside: dialog
            )
        }
        await s.shot("abort-question-uncounted", of: window)
        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Abort the merge?", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Abort the merge?", in: window) == nil, "the question closed", got: "still open")
        }
        try await s.prepare("Make the index readable again") {
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: index)
        }

        try await s.step("Click Abort merge") {
            let bar = try s.ui.requireOperationBar(conflicted, in: window)
            try s.user.press(try s.ui.button("Abort merge", in: window, inside: bar))
        } expect: {
            let dialog = try s.ui.requireDialog("Abort the merge?", in: window)
            _ = try s.ui.label("main goes back to where it was before the merge.", in: window, inside: dialog)
            _ = try s.ui.label("Resolutions in 1 file are lost.", in: window, inside: dialog)
        }
        await s.shot("abort-question", of: window)

        try await s.step("Confirm Abort merge") {
            let dialog = try s.ui.requireDialog("Abort the merge?", in: window)
            try s.user.press(try s.ui.button("Abort merge", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Abort the merge?", in: window) == nil, "the question closed", got: "still open")
            try s.check(!(try await s.disk.hasGitPath("MERGE_HEAD", in: repo)), "no MERGE_HEAD", got: "still there")
            let status = try await s.disk.porcelainStatus(of: repo)
            try s.check(status.isEmpty, "git status clean", got: status)
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), before, "HEAD")
            try s.check(s.ui.operationBar(in: window) == nil, "no bar", got: s.ui.operationBar(in: window)?.text ?? "")
            try ScenarioCheckFailure.requireEqual(try s.ui.titleBranch(in: window).text, "main", "the title bar")
        }

        try await s.prepare("Start git merge topic again; it stops on \(file)") {
            try await s.disk.stopOnConflict(["merge", "topic"], leaving: "MERGE_HEAD", in: repo)
        }
        try await s.step("Look at the bar of the second merge") {
        } expect: {
            try requireBar(conflicted, continueEnabled: false, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                try s.ui.titleBranch(in: window).text,
                "main · merging",
                "the title bar"
            )
        }

        try await s.prepare("Write \(file) without conflict markers, as an editor saves it") {
            try s.disk.write("# shop from main and topic\n", to: file, in: repo)
        }
        try await s.step("Look at the bar once the markers are gone") {
        } expect: {
            try requireBar(resolved, continueEnabled: true, in: window, s: s)
        }

        try await s.prepare("git add \(file)") {
            _ = try await s.disk.git(["add", "--", file], in: repo)
        }
        try await s.step("Look at the bar once the file is staged") {
        } expect: {
            try requireBar(staged, continueEnabled: true, in: window, s: s)
        }
        await s.shot("merge-resolved", of: window)

        try await s.step("Click Continue") {
            let bar = try s.ui.requireOperationBar(staged, in: window)
            try s.user.press(try s.ui.button("Continue", in: window, inside: bar))
        } expect: {
            try s.check(!(try await s.disk.hasGitPath("MERGE_HEAD", in: repo)), "no MERGE_HEAD", got: "still there")
            let parents = try await s.disk.parents(in: repo)
            let topic = try await s.disk.hash(of: "topic", in: repo)
            try s.check(
                parents == [before, topic],
                "a merge commit of main \(before.prefix(7)) and topic \(topic.prefix(7))",
                got: "HEAD with parents \(parents.map { String($0.prefix(7)) })"
            )
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(file, in: repo),
                "# shop from main and topic\n",
                "the merged \(file)"
            )
            let status = try await s.disk.porcelainStatus(of: repo)
            try s.check(status.isEmpty, "git status clean", got: status)
            try s.check(s.ui.operationBar(in: window) == nil, "no bar", got: s.ui.operationBar(in: window)?.text ?? "")
            try ScenarioCheckFailure.requireEqual(try s.ui.titleBranch(in: window).text, "main", "the title bar")
        }
        await s.shot("merged", of: window)
        try await mergeInFiles(repo: repo, window: window, project: project, s: s)
        try await mergeInCommit(repo: repo, window: window, s: s)
    }

    static let mergedText = "# shop from main and topic\n"
    static let hotfixBar = "Merge of hotfix in progress · 1 file with conflicts"

    /// A third merge stops on the file: Files shows the bar over it, whose Merge… opens the editor; Cancel
    /// closes it and writes nothing.
    private static func mergeInFiles(repo: URL, window: NSWindow, project: ProjectStore, s: ScenarioContext)
        async throws
    {
        try await s.prepare("Start git merge hotfix; it stops on \(file)") {
            try await s.disk.stopOnConflict(["merge", "hotfix"], leaving: "MERGE_HEAD", in: repo)
        }
        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            try s.check(
                project.viewState.mode == .workspaces && project.viewState.isFilesPanelShown,
                "the Files panel",
                got: "\(project.viewState.mode)"
            )
            _ = try treeRow(file, in: window, s: s)
        }
        let files = try s.ui.files(of: project)
        try await s.step("Click \(file) in the tree") {
            try s.user.press(try treeRow(file, in: window, s: s))
        } expect: {
            let active = try s.found(files.active, "a file open in the editor")
            try ScenarioCheckFailure.requireEqual(active.path, file, "the open file")
            let editor = try s.ui.editorText(in: window)
            try s.check(ConflictMarkers.wholeConflict(in: editor.string), "conflict markers", got: editor.string)
            _ = try s.ui.button("Merge…", in: window)
        }
        await s.shot("files-conflict-bar", of: window)

        try await s.step("Click Merge… over the file", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Merge…", in: window))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            _ = try s.ui.label("1 change · 1 conflict", in: window, inside: editor)
        }
        await s.shot("files-merge-editor", of: window)

        try await s.step("Click Cancel") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: editor))
        } expect: {
            try s.check(s.ui.dialog("Merge \(file)", in: window) == nil, "Merge… closed", got: "still open")
            let text = try s.disk.read(file, in: repo)
            try s.check(ConflictMarkers.wholeConflict(in: text), "\(file) left with its markers", got: text)
            let unmerged = try await s.disk.git(["diff", "--name-only", "--diff-filter=U"], in: repo)
            try ScenarioCheckFailure.requireEqual(unmerged, file, "the files git still waits on")
        }
    }

    /// Resolve… of the file in Commit opens Merge… over the window; » takes main's line, × ignores hotfix's,
    /// Apply writes and stages the file, and Continue of the bar commits the merge.
    private static func mergeInCommit(repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        let before = try await s.disk.hash(in: repo)
        try await s.step("Press ⌘K (Commit…)") {
            try s.user.press("k", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            _ = try bar(hotfixBar, in: dialog, s: s)
            _ = try s.ui.label("Resolve…", in: window, inside: dialog)
        }

        var take: NSView?
        try await s.step("Click Resolve… of \(file)", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let resolve = try s.ui.label("Resolve…", in: window, inside: dialog)
            try UIProbe.requireWhole(resolve, "Resolve…")
            try s.user.click(
                at: resolve.convert(NSPoint(x: resolve.bounds.midX, y: resolve.bounds.midY), to: nil),
                in: window
            )
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            _ = try s.ui.label("1 change · 1 conflict", in: window, inside: editor)
            // The gutters are laid out on the next pass after the editor shows.
            let takes = UIProbe.subtree(editor).filter { view in
                view is NSControl && UIProbe.isOnScreen(view) && view.accessibilityLabel() == "Accept into Result"
            }
            try s.check(takes.count == 2, "» and « of the conflict laid out", got: "\(takes.count) of them")
            take = takes.min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        }
        await s.shot("commit-merge-editor", of: window)

        var ignore: NSView?
        try await s.step("Click » of the conflict") {
            try s.user.press(try s.found(take, "» of the conflict"))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            _ = try s.ui.label("1 change · 1 conflict", in: window, inside: editor)
            ignore = try s.ui.mergeRightSideWaiting(in: editor)
        }

        try await s.step("Click × of the conflict's right side") {
            try s.user.press(try s.found(ignore, "× of the conflict's right side"))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            _ = try s.ui.label("All changes resolved", in: window, inside: editor)
        }

        try await s.step("Click Apply", within: .seconds(30)) {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try s.ui.button("Apply", in: window, inside: editor))
        } expect: {
            try s.check(s.ui.dialog("Merge \(file)", in: window) == nil, "Merge… closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), mergedText, "the resolved \(file)")
            let unmerged = try await s.disk.git(["diff", "--name-only", "--diff-filter=U"], in: repo)
            try ScenarioCheckFailure.requireEqual(unmerged, "", "the files git still waits on")
            // Staged as resolved: one entry at stage 0, main's own text, so nothing differs from HEAD.
            let index = try await s.disk.git(["ls-files", "--stage", "--", file], in: repo)
            try s.check(index.hasSuffix(" 0\t\(file)"), "\(file) staged as resolved", got: index)
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let shown = try bar("Merge of hotfix in progress", in: dialog, s: s)
            let proceed = try s.ui.button("Continue", in: window, inside: shown)
            try s.check(proceed.isEnabled, "Continue enabled", got: "grey")
        }

        try await s.step("Click Continue", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let shown = try bar("Merge of hotfix in progress", in: dialog, s: s)
            try s.user.press(try s.ui.button("Continue", in: window, inside: shown))
        } expect: {
            try s.check(!(try await s.disk.hasGitPath("MERGE_HEAD", in: repo)), "no MERGE_HEAD", got: "still there")
            let parents = try await s.disk.parents(in: repo)
            let hotfixHead = try await s.disk.hash(of: "hotfix", in: repo)
            try s.check(
                parents == [before, hotfixHead],
                "a merge commit of main and hotfix",
                got: "HEAD with parents \(parents.map { String($0.prefix(7)) })"
            )
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), mergedText, "the merged \(file)")
        }
        await s.shot("commit-merged", of: window)
    }

    /// The tree row of `name`, whatever status follows its name.
    private static func treeRow(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let rows = s.ui.treeRows(in: window)
        let row = rows.first { $0.accessibilityLabel()?.hasPrefix(name) == true }
        return try s.found(row, "a tree row \(name)", got: s.ui.treeRowNames(in: window).joined(separator: " | "))
    }

    /// The operation bar inside `dialog` that reads `text`.
    private static func bar(_ text: String, in dialog: NSView, s: ScenarioContext) throws -> NSView {
        let labels = UIProbe.subtree(dialog).compactMap { $0 as? NSTextField }.filter(UIProbe.isOnScreen)
        let label = labels.first { $0.stringValue == text }
        let leads = labels.map(\.stringValue).filter { $0.hasPrefix("Merge of") }
        return try s.found(label?.superview, "the bar “\(text)” in the window", got: leads.joined(separator: " | "))
    }

    /// Fails unless the bar reads `text`, its Abort merge enabled and Continue as `continueEnabled`.
    static func requireBar(_ text: String, continueEnabled: Bool, in window: NSWindow, s: ScenarioContext) throws {
        let bar = try s.ui.requireOperationBar(text, in: window)
        let abort = try s.ui.button("Abort merge", in: window, inside: bar)
        try s.check(abort.isEnabled, "Abort merge enabled", got: "disabled")
        let proceed = try s.ui.button("Continue", in: window, inside: bar)
        try s.check(
            proceed.isEnabled == continueEnabled,
            continueEnabled ? "Continue enabled" : "Continue grey while the conflict stays",
            got: proceed.isEnabled ? "enabled" : "grey"
        )
    }
}
#endif
