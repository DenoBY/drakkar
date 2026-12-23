#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Conflicts no edit of a file resolves, resolved by a choice in Drakkar.
///
/// A merge of topic into main stops on a file topic deleted, a binary file, a submodule and a file of main
/// against a folder of topic. Resolve… of each in Commit opens Resolve conflict over the window: Delete of the
/// file edited after the stop asks and moves it to the Trash, Keep folder, Accept topic of the binary file and
/// of the submodule; Continue then commits the merge with what was chosen.
///
/// In a workspace, Merge into main… stops on a file each side deleted; Resolve myself opens Conflicts, whose
/// buttons for such a file are Keep and Delete; the summary says kept and deleted.
enum ConflictChoicesScenario {
    static let helper = "daemon/helper.py"
    static let logo = "assets/logo.bin"
    static let config = "config"
    /// Where git moves main's file `config` while topic's folder takes its name.
    static let aside = "config~HEAD"
    static let lib = "lib"
    static let edited = "def help():\n    return 'edited after the stop'\n"
    static let topicLogo = "logo from topic\u{0}\u{2}\n"
    static let mainLogo = "logo from main\u{0}\u{3}\n"
    static let oldDocs = "docs/old.md"
    static let notes = "notes.md"
    static let mainDocs = "# Old docs, updated on main\n"
    static let workspaceNotes = "notes from the workspace\n"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/ResolveConflictDialog.swift",
            "Sources/DrakkarUI/Git/CommitDialog.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarUI/Git/OperationBar.swift",
            "Sources/DrakkarUI/Review/CheckTree.swift",
            "Sources/DrakkarUI/Review/ConflictsDialog.swift",
            "Sources/DrakkarUI/Review/ConflictsTable.swift",
            "Sources/DrakkarUI/Review/ReviewCoordinator.swift",
            "Sources/DrakkarUI/Review/ReviewMetrics.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
            "Sources/DrakkarState/Git/ConflictPick.swift",
            "Sources/DrakkarState/Git/AskFirst.swift",
            "Sources/DrakkarState/Git/OperationText.swift",
            "Sources/DrakkarState/Git/OperationText+Choice.swift",
            "Sources/DrakkarState/Git/CommitStore.swift",
            "Sources/DrakkarState/Files/ConflictMerge.swift",
            "Sources/DrakkarState/Review/Conflicts/ReviewConflicts+Actions.swift",
            "Sources/DrakkarState/Review/Conflicts/ReviewConflicts+Resolve.swift",
            "Sources/DrakkarState/Review/ConflictsTypes.swift",
            "Sources/DrakkarState/Review/ReviewTypes.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Resolve.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+ConflictKinds.swift",
            "Sources/DrakkarModel/Files/TextReadLimit.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Operation.swift",
            "Sources/DrakkarHost/Git/WorkTreeFile.swift",
            "Sources/Drakkar/Debug/Scenarios/MergeToolScenario.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "A merge stops on a deleted file, a binary file, a submodule and a file against a folder: Resolve… in "
            + "Commit opens Resolve conflict over it; Delete of an edited file asks and trashes it, Keep folder, "
            + "Accept topic of the binary and the submodule, Continue commits the merge; in a workspace, Resolve "
            + "myself's Conflicts offers Keep and Delete for deleted files and sums up kept and deleted"
    ) { s in
        let (repo, two) = try await s.prepare(
            "Make shop with a submodule lib; topic deletes \(helper), changes \(logo), moves lib and adds a folder "
                + "\(config)/; main changes them, moves lib elsewhere and adds a file \(config)"
        ) {
            try await makeRepository(s: s)
        }
        let before = try await s.prepare("Start git merge topic on main; it stops on four conflicts") {
            let head = try await s.disk.hash(in: repo)
            try await s.disk.stopOnConflict(["merge", "topic"], leaving: "MERGE_HEAD", in: repo)
            return head
        }
        try await s.prepare("claude edits \(helper) after the merge stopped") {
            try s.disk.write(edited, to: helper, in: repo)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await resolveInCommit(repo: repo, two: two, before: before, window: window, s: s)
        try await keepAndDeleteInReview(repo: repo, window: window, project: project, s: s)
    }

    /// The library `library` with commits two and three apart, and `shop` stopped short of its merge of
    /// topic: returns shop and the commit topic moves lib to.
    private static func makeRepository(s: ScenarioContext) async throws -> (URL, String) {
        let library = try await s.disk.makeGitRepository("library")
        try await s.disk.commit("One", writing: ["lib.txt": "1\n"], in: library)
        _ = try await s.disk.git(["switch", "-q", "-c", "two"], in: library)
        try await s.disk.commit("Two", writing: ["lib.txt": "2\n"], in: library)
        let two = try await s.disk.hash(in: library)
        _ = try await s.disk.git(["switch", "-q", "-c", "three", "main"], in: library)
        try await s.disk.commit("Three", writing: ["lib.txt": "3\n"], in: library)
        let three = try await s.disk.hash(in: library)
        _ = try await s.disk.git(["switch", "-q", "main"], in: library)

        let repo = try await s.disk.makeGitRepository("shop")
        let source = library.path(percentEncoded: false)
        _ = try await s.disk.git(
            ["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", source, lib],
            in: repo
        )
        try await s.disk.commit(
            "Base",
            writing: [
                helper: "def help():\n    pass\n", logo: "logo\u{0}\u{1}\n", oldDocs: "# Old docs\n",
                notes: "notes\n",
            ],
            in: repo
        )
        let folder = repo.appending(path: lib, directoryHint: .isDirectory)
        _ = try await s.disk.git(["switch", "-q", "-c", "topic"], in: repo)
        try FileManager.default.removeItem(at: repo.appending(path: helper))
        _ = try await s.disk.git(["checkout", "-q", two], in: folder)
        try await s.disk.commit("Topic", writing: [logo: topicLogo, "\(config)/y.txt": "y: topic\n"], in: repo)
        _ = try await s.disk.git(["switch", "-q", "main"], in: repo)
        _ = try await s.disk.git(["checkout", "-q", three], in: folder)
        try await s.disk.commit(
            "Main",
            writing: [helper: "def help():\n    return 'main'\n", logo: mainLogo, config: "config from main\n"],
            in: repo
        )
        return (repo, two)
    }

    // MARK: - Commit

    /// Resolve… of each conflict in Commit, a choice in Resolve conflict, then Continue.
    private static func resolveInCommit(repo: URL, two: String, before: String, window: NSWindow, s: ScenarioContext)
        async throws
    {
        try await s.step("Press ⌘K (Commit…)") {
            try s.user.press("k", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try requireBar(
                "Merge of topic in progress · 4 files with conflicts",
                continueEnabled: false,
                in: dialog,
                s: s
            )
            for name in ["helper.py", "logo.bin", aside, lib] {
                _ = try s.found(resolveLink(of: try fileRow(name, in: dialog, s: s)), "Resolve… of \(name)")
            }
        }

        try await clickResolve(of: "helper.py", window: window, s: s) { dialog in
            _ = try s.ui.label(helper, in: window, inside: dialog)
            _ = try s.ui.label("topic deleted it; main changed it.", in: window, inside: dialog)
            for side in ["main", "current", "topic", "incoming", "deleted"] {
                _ = try s.ui.label(side, in: window, inside: dialog)
            }
            try requireChoices(["Keep", "Delete"], in: dialog, window: window, s: s)
        }
        await s.shot("resolve-deleted", of: window)

        let question = "Delete \(helper)?"
        try await s.step("Click Delete") {
            let dialog = try s.ui.requireDialog("Resolve conflict", in: window)
            try s.user.press(try s.ui.button("Delete", in: window, inside: dialog))
        } expect: {
            let asked = try s.ui.requireDialog(question, in: window)
            _ = try s.ui.label(
                "It was changed after the merge stopped. The changes are lost.",
                in: window,
                inside: asked
            )
            _ = try s.ui.button("Cancel", in: window, inside: asked)
            try s.check(
                try s.disk.read(helper, in: repo) == edited,
                "\(helper) untouched while it asks",
                got: "changed"
            )
        }
        await s.shot("delete-question", of: window)

        try await s.step("Confirm Delete", within: .seconds(30)) {
            let asked = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Delete", in: window, inside: asked))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question closed", got: "still open")
            try s.check(s.ui.dialog("Resolve conflict", in: window) == nil, "Resolve conflict closed", got: "open")
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try requireBar(
                "Merge of topic in progress · 3 files with conflicts",
                continueEnabled: false,
                in: dialog,
                s: s
            )
            try await requireResolved(helper, name: "helper.py", in: dialog, repo: repo, s: s)
            try s.check(!s.disk.exists(repo.appending(path: helper)), "\(helper) off the disk", got: "still there")
            try ScenarioCheckFailure.requireEqual(
                try await s.disk.git(["ls-files", "--stage", "--", helper], in: repo),
                "",
                "\(helper) in the index"
            )
            try ScenarioCheckFailure.requireEqual(try trashed("helper.py", s: s), edited, "the trashed \(helper)")
        }

        try await clickResolve(of: aside, window: window, s: s) { dialog in
            _ = try s.ui.label(config, in: window, inside: dialog)
            _ = try s.ui.label(
                "main has a file \(config), topic a folder \(config)/. Only one can stay.",
                in: window,
                inside: dialog
            )
            _ = try s.ui.label("file \(config) · 1 line", in: window, inside: dialog)
            _ = try s.ui.label("folder \(config)/ · 1 file", in: window, inside: dialog)
            try requireChoices(["Keep file", "Keep folder"], in: dialog, window: window, s: s)
        }
        await s.shot("resolve-folder", of: window)

        try await s.step("Click Keep folder", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Resolve conflict", in: window)
            try s.user.press(try s.ui.button("Keep folder", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Resolve conflict", in: window) == nil, "Resolve conflict closed", got: "open")
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try requireBar(
                "Merge of topic in progress · 2 files with conflicts",
                continueEnabled: false,
                in: dialog,
                s: s
            )
            try await requireResolved(aside, name: aside, in: dialog, repo: repo, s: s)
            try s.check(!s.disk.exists(repo.appending(path: aside)), "\(aside) off the disk", got: "still there")
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read("\(config)/y.txt", in: repo),
                "y: topic\n",
                "the folder"
            )
            try ScenarioCheckFailure.requireEqual(
                try trashed(aside, s: s),
                "config from main\n",
                "the trashed \(aside)"
            )
        }

        try await clickResolve(of: "logo.bin", window: window, s: s) { dialog in
            _ = try s.ui.label(
                "Both changed it. It is binary, so git can’t combine the two.",
                in: window,
                inside: dialog
            )
            _ = try s.ui.label("binary · \(mainLogo.utf8.count) B", in: window, inside: dialog)
            _ = try s.ui.label("binary · \(topicLogo.utf8.count) B", in: window, inside: dialog)
            try requireChoices(["Accept main", "Accept topic"], in: dialog, window: window, s: s)
        }
        await s.shot("resolve-binary", of: window)

        try await s.step("Click Accept topic", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Resolve conflict", in: window)
            try s.user.press(try s.ui.button("Accept topic", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Resolve conflict", in: window) == nil, "Resolve conflict closed", got: "open")
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try requireBar(
                "Merge of topic in progress · 1 file with conflicts",
                continueEnabled: false,
                in: dialog,
                s: s
            )
            try await requireResolved(logo, name: "logo.bin", in: dialog, repo: repo, s: s)
            try ScenarioCheckFailure.requireEqual(try s.disk.read(logo, in: repo), topicLogo, "the accepted \(logo)")
        }

        try await clickResolve(of: lib, window: window, s: s) { dialog in
            _ = try s.ui.label("Both moved the submodule \(lib), to different commits.", in: window, inside: dialog)
            _ = try s.ui.label("commit \(two.prefix(7)) Two", in: window, inside: dialog)
            try requireChoices(["Accept main", "Accept topic"], in: dialog, window: window, s: s)
        }
        await s.shot("resolve-submodule", of: window)

        try await s.step("Click Accept topic", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Resolve conflict", in: window)
            try s.user.press(try s.ui.button("Accept topic", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Resolve conflict", in: window) == nil, "Resolve conflict closed", got: "open")
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try requireBar("Merge of topic in progress", continueEnabled: true, in: dialog, s: s)
            try await requireResolved(lib, name: lib, in: dialog, repo: repo, s: s)
            let index = try await s.disk.git(["ls-files", "--stage", "--", lib], in: repo)
            try s.check(index.hasPrefix("160000 \(two) 0"), "lib at topic's commit in the index", got: index)
            let folder = repo.appending(path: lib, directoryHint: .isDirectory)
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: folder), two, "the folder lib's commit")
        }
        await s.shot("all-chosen", of: window)

        try await s.step("Click Continue", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let bar = try requireBar("Merge of topic in progress", continueEnabled: true, in: dialog, s: s)
            try s.user.press(try s.ui.button("Continue", in: window, inside: bar))
        } expect: {
            try s.check(!(try await s.disk.hasGitPath("MERGE_HEAD", in: repo)), "no MERGE_HEAD", got: "still there")
            let parents = try await s.disk.parents(in: repo)
            let topic = try await s.disk.hash(of: "topic", in: repo)
            try s.check(
                parents == [before, topic],
                "a merge commit of main and topic",
                got: "HEAD with parents \(parents.map { String($0.prefix(7)) })"
            )
            let tree = try await s.disk.git(["ls-tree", "-r", "--name-only", "HEAD"], in: repo).split(separator: "\n")
                .map(String.init)
            try s.check(
                tree.contains("\(config)/y.txt") && !tree.contains(config) && !tree.contains(aside)
                    && !tree.contains(helper),
                "topic's folder \(config)/ and no \(helper) in the commit",
                got: tree.joined(separator: ", ")
            )
            try ScenarioCheckFailure.requireEqual(
                try await s.disk.hash(of: "HEAD:\(lib)", in: repo),
                two,
                "lib's commit"
            )
            try ScenarioCheckFailure.requireEqual(
                try await s.disk.hash(of: "HEAD:\(logo)", in: repo),
                try await s.disk.hash(of: "topic:\(logo)", in: repo),
                "the committed \(logo)"
            )
            let status = try await s.disk.porcelainStatus(of: repo)
            try s.check(status.isEmpty, "git status clean", got: status)
            // Commit lays itself out again without the bar: its footer is pressed only once it fits.
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            // Off while git commits the merge: on once the window has its answer.
            let cancel = try s.ui.button("Cancel", in: window, inside: dialog)
            try s.check(cancel.isEnabled, "Cancel on", got: "off")
        }
        await s.shot("commit-merged", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Commit to", in: window) == nil, "Commit closed", got: "still open")
        }
    }

    /// Clicks Resolve… of the file row `name` in Commit; Resolve conflict opens over Commit, which stays.
    private static func clickResolve(
        of name: String,
        window: NSWindow,
        s: ScenarioContext,
        expect: @escaping @MainActor (DialogView) async throws -> Void
    ) async throws {
        try await s.step("Click Resolve… of \(name)", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let resolve = try s.found(resolveLink(of: try fileRow(name, in: dialog, s: s)), "Resolve… of \(name)")
            try UIProbe.requireWhole(resolve, "Resolve… of \(name)")
            try s.user.click(
                at: resolve.convert(NSPoint(x: resolve.bounds.midX, y: resolve.bounds.midY), to: nil),
                in: window
            )
        } expect: {
            let dialog = try s.ui.requireDialog("Resolve conflict", in: window)
            try s.check(s.ui.dialog("Commit to", in: window) != nil, "Commit still open under it", got: "closed")
            _ = try s.ui.label("Esc cancel", in: window, inside: dialog)
            try await expect(dialog)
        }
    }

    /// Fails unless the footer of Resolve conflict holds Cancel and `choices`, no other.
    private static func requireChoices(_ choices: [String], in dialog: DialogView, window: NSWindow, s: ScenarioContext)
        throws
    {
        let titles = dialog.subviews.compactMap { $0 as? ChromeButton }.filter { !$0.isHidden }.map(\.title)
        try s.check(
            Set(titles) == Set(["Cancel"] + choices),
            "Cancel, \(choices.joined(separator: ", "))",
            got: titles.joined(separator: ", ")
        )
    }

    /// Fails while `path` waits in git's index or its row `name` in Commit still offers Resolve….
    private static func requireResolved(
        _ path: String,
        name: String,
        in dialog: NSView,
        repo: URL,
        s: ScenarioContext
    ) async throws {
        let unmerged = try await s.disk.git(["ls-files", "--unmerged", "--", path], in: repo)
        try s.check(unmerged.isEmpty, "\(path) resolved in git's index", got: unmerged)
        let row = UIProbe.subtree(dialog).first {
            $0.accessibilityRole() == .checkBox && $0.accessibilityLabel() == name
        }
        try s.check(row.flatMap(resolveLink) == nil, "no Resolve… of \(name)", got: "still there")
    }

    /// The file row `name` of Commit's tree.
    private static func fileRow(_ name: String, in dialog: NSView, s: ScenarioContext) throws -> NSView {
        let rows = UIProbe.subtree(dialog).filter { $0.accessibilityRole() == .checkBox && UIProbe.isOnScreen($0) }
        return try s.found(
            rows.first { $0.accessibilityLabel() == name },
            "the row \(name)",
            got: rows.compactMap { $0.accessibilityLabel() }.joined(separator: " | ")
        )
    }

    /// Resolve… of a file row; `nil` once the file is resolved.
    private static func resolveLink(of row: NSView) -> NSTextField? {
        row.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "Resolve…" && !$0.isHidden }
    }

    /// The operation bar inside `dialog`, which must read `text` with Continue as `continueEnabled`.
    @discardableResult
    private static func requireBar(_ text: String, continueEnabled: Bool, in dialog: NSView, s: ScenarioContext)
        throws -> NSView
    {
        let labels = UIProbe.subtree(dialog).compactMap { $0 as? NSTextField }.filter(UIProbe.isOnScreen)
        let leads = labels.map(\.stringValue).filter { $0.hasPrefix("Merge of") }
        let bar = try s.found(
            labels.first { $0.stringValue == text }?.superview,
            "the bar “\(text)”",
            got: leads.joined(separator: " | ")
        )
        let proceed = try s.found(
            UIProbe.subtree(bar).compactMap { $0 as? ChromeButton }.first { $0.title == "Continue" },
            "Continue in the bar"
        )
        try s.check(
            proceed.isEnabled == continueEnabled,
            continueEnabled ? "Continue enabled" : "Continue grey while conflicts stay",
            got: proceed.isEnabled ? "enabled" : "grey"
        )
        return bar
    }

    /// The text of the one item of the scenario's Trash named `name`.
    private static func trashed(_ name: String, s: ScenarioContext) throws -> String {
        let trash = s.root.url.appending(path: "Trash", directoryHint: .isDirectory)
        let items = (try? FileManager.default.contentsOfDirectory(atPath: trash.path(percentEncoded: false))) ?? []
        let item = try s.found(
            items.first { $0.hasSuffix("-" + name) },
            "\(name) in the scenario's Trash",
            got: items.joined(separator: ", ")
        )
        return try String(contentsOf: trash.appending(path: item), encoding: .utf8)
    }

    // MARK: - Review

    /// Merge into main… of a workspace stops on a file each side deleted; Resolve myself, Keep and Delete in
    /// Conflicts, Commit and merge into main.
    private static func keepAndDeleteInReview(repo: URL, window: NSWindow, project: ProjectStore, s: ScenarioContext)
        async throws
    {
        let (workspace, pane) = try await MergeToolScenario.claudeInNewWorkspace(
            window: window,
            project: project,
            s: s
        )
        let name = workspace.name
        try await s.prepare("claude in \(name) starts and waits (SessionStart)") {
            let session = try s.found(pane.sessionID, "the session Drakkar started claude with")
            s.app.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
        }
        let main = try await s.prepare(
            "claude deletes \(oldDocs) and changes \(notes) in \(name); main changes \(oldDocs) and deletes \(notes)"
        ) {
            try FileManager.default.removeItem(at: workspace.path.appending(path: oldDocs))
            try await s.disk.commit("Drop old docs", writing: [notes: workspaceNotes], in: workspace.path)
            try FileManager.default.removeItem(at: repo.appending(path: notes))
            try await s.disk.commit("Update docs", writing: [oldDocs: mainDocs], in: repo)
            return try await s.disk.hash(in: repo)
        }

        try await s.step("Press ⌘4 (Review of the workspace)", within: .seconds(30)) {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            try s.check(!pane.displayStatus.isBusy, "claude idle", got: "\(pane.displayStatus)")
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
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
            let resolve = try s.ui.button("Resolve myself", in: window, inside: dialog)
            try s.check(resolve.isEnabled, "Resolve myself enabled", got: "disabled")
        }
        try await s.step("Click Resolve myself", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Can’t merge cleanly", in: window)
            try s.user.press(try s.ui.button("Resolve myself", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            let rows = rowsOf(dialog).map(\.path)
            try s.check(Set(rows) == [oldDocs, notes], "\(oldDocs) and \(notes) to resolve", got: "\(rows)")
        }

        try await s.step("Click \(oldDocs)") {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.user.click(at: try UIProbe.emptySpot(of: try conflictRow(oldDocs, in: dialog, s: s)), in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            _ = try s.ui.label("Deleted on \(name), changed on main.", in: window, inside: dialog)
            try requireDeletedButtons(in: dialog, name: name, window: window, s: s)
        }
        await s.shot("conflicts-deleted", of: window)

        try await s.step("Click Keep", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.user.press(try s.ui.button("Keep", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.check(
                rowsOf(dialog).map(\.path) == [notes],
                "only \(notes) left",
                got: "\(rowsOf(dialog).map(\.path))"
            )
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(oldDocs, in: workspace.path),
                mainDocs,
                "kept \(oldDocs)"
            )
            let index = try await s.disk.git(["ls-files", "--stage", "--", oldDocs], in: workspace.path)
            try s.check(index.hasSuffix(" 0\t\(oldDocs)"), "\(oldDocs) staged as resolved", got: index)
        }

        try await s.step("Click \(notes)") {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.user.click(at: try UIProbe.emptySpot(of: try conflictRow(notes, in: dialog, s: s)), in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            _ = try s.ui.label("Deleted on main, changed on \(name).", in: window, inside: dialog)
            try requireDeletedButtons(in: dialog, name: name, window: window, s: s)
        }

        try await s.step("Click Delete", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.user.press(try s.ui.button("Delete", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            _ = try s.ui.label("All 2 files resolved. main is still untouched.", in: window, inside: dialog)
            _ = try s.ui.label("kept", in: window, inside: dialog)
            _ = try s.ui.label("deleted", in: window, inside: dialog)
            try s.check(!s.disk.exists(workspace.path.appending(path: notes)), "\(notes) off the disk", got: "there")
            try ScenarioCheckFailure.requireEqual(try trashed(notes, s: s), workspaceNotes, "the trashed \(notes)")
            let unmerged = try await s.disk.git(["diff", "--name-only", "--diff-filter=U"], in: workspace.path)
            try ScenarioCheckFailure.requireEqual(unmerged, "", "the files git still waits on")
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), main, "main's HEAD")
        }
        await s.shot("conflicts-resolved", of: window)

        try await s.step("Click Commit and merge into main", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Conflicts", in: window)
            try s.user.press(try s.ui.button("Commit and merge into main", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Conflicts", in: window) == nil, "Conflicts closed", got: "still open")
            let parents = try await s.disk.parents(in: repo)
            try s.check(parents.first == main && parents.count == 2, "a merge commit on main", got: "\(parents)")
            let tree = try await s.disk.git(["ls-tree", "-r", "--name-only", "HEAD"], in: repo).split(separator: "\n")
                .map(String.init)
            try s.check(
                tree.contains(oldDocs) && !tree.contains(notes),
                "\(oldDocs) kept and \(notes) deleted on main",
                got: tree.joined(separator: ", ")
            )
            try ScenarioCheckFailure.requireEqual(try s.disk.read(oldDocs, in: repo), mainDocs, "main's \(oldDocs)")
        }
    }

    /// Fails unless Conflicts offers Keep, Delete and a grey Merge… for the file selected, and no Accept.
    private static func requireDeletedButtons(in dialog: NSView, name: String, window: NSWindow, s: ScenarioContext)
        throws
    {
        for title in ["Keep", "Delete"] {
            let button = try s.ui.button(title, in: window, inside: dialog)
            try s.check(button.isEnabled, "\(title) enabled", got: "grey")
        }
        let merge = try s.ui.button("Merge…", in: window, inside: dialog)
        try s.check(!merge.isEnabled, "Merge… grey", got: "enabled")
        for side in [name, "main"] {
            try s.check(
                (try? s.ui.button("Accept \(side)", in: window, inside: dialog)) == nil,
                "no Accept \(side)",
                got: "shown"
            )
        }
    }

    /// The rows of the Conflicts table on screen, top to bottom, by their path.
    static func rowsOf(_ dialog: NSView) -> [(path: String, row: NSView)] {
        UIProbe.subtree(dialog)
            .filter { $0.accessibilityRole() == .row && UIProbe.isOnScreen($0) }
            .compactMap { row in row.accessibilityLabel().map { (path: $0, row: row) } }
            .sorted { $0.row.convert($0.row.bounds, to: nil).maxY > $1.row.convert($1.row.bounds, to: nil).maxY }
    }

    static func conflictRow(_ path: String, in dialog: NSView, s: ScenarioContext) throws -> NSView {
        let rows = rowsOf(dialog)
        return try s.found(rows.first { $0.path == path }?.row, "the row \(path)", got: "\(rows.map(\.path))")
    }
}
#endif
