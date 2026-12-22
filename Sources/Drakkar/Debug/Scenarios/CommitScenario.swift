#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Commit from the smallest window, then a pre-commit hook with a long failure.
///
/// ⌘K lists the changed files ticked, the user clears one, ticks with Tab and Space, writes the message and
/// commits; git has the commit with that message and those files. Then a pre-commit hook prints 200 lines and fails: the error
/// and its first lines show, Show all opens them, the dialog still fits and nothing is committed. Last, a hook that
/// takes its time: Esc and Cancel wait for the commit, which closes the window when it is made.
enum CommitScenario {
    static let files = ["cart.txt", "receipt.txt", "notes.txt"]
    static let message = "Rework the cart and the receipt"
    static let hookLines = 200

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Git/",
            "Sources/DrakkarModel/Text/",
            "Sources/DrakkarUI/Git/CommitDialog.swift",
            "Sources/DrakkarUI/Git/GitErrorView.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarState/Git/GitFlow.swift",
            "Sources/DrakkarState/Git/CommitStore+Push.swift",
            "Sources/DrakkarUI/Git/GitViews.swift",
            "Sources/DrakkarUI/Review/CheckTree.swift",
            "Sources/DrakkarUI/Review/ReviewDialogParts.swift",
            "Sources/DrakkarState/Git/CommitStore.swift",
            "Sources/DrakkarState/Review/FileChecks.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
        ).adding(Scenarios.hostGit),
        summary:
            "⌘K in a 860×420 window: three changed files ticked, one cleared, Tab and Space in the files, a message, "
            + "Commit: git has the "
            + "commit with that message and two files; a pre-commit hook that prints \(hookLines) lines and "
            + "fails shows the error folded, Show all opens it, the dialog fits, nothing committed; with a slow hook "
            + "Esc and Cancel wait, and the commit closes the window"
    ) { s in
        let repo = try await s.prepare("Make shop with \(files.joined(separator: ", "))") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit(
                "Add the files",
                writing: Dictionary(uniqueKeysWithValues: files.map { ($0, "\($0)\n") }),
                in: repo
            )
            return repo
        }
        let window = try await s.openProject(repo)
        try await s.useSmallestWindow(window)
        try await s.prepare("claude edits the three files") {
            for file in files { try s.disk.write("\(file)\nedited\n", to: file, in: repo) }
        }

        try await s.step("Press ⌘K (Commit…)") {
            try s.user.press("k", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            for file in files {
                try ScenarioCheckFailure.requireEqual(try tick(of: file, in: dialog, s: s), 1, "the box of \(file)")
            }
            _ = try s.ui.button("Commit 3 files", in: window, inside: dialog)
            // The message has the keyboard: the dialog's body scrolls to it.
            try requireMessageInSight(in: window, s: s)
        }
        await s.shot("commit-open", of: window)

        try await s.step("Click the box of notes.txt") {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try fileRow("notes.txt", in: dialog, s: s))
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try ScenarioCheckFailure.requireEqual(
                try tick(of: "notes.txt", in: dialog, s: s),
                0,
                "the box of notes.txt"
            )
            _ = try s.ui.button("Commit 2 files", in: window, inside: dialog)
        }

        try await s.step("Press Tab: the keyboard goes to the files") {
            s.user.pressInFocus("\t", [], in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(s.ui.focus(in: window), "CheckTree", "what has the keyboard")
        }
        await s.shot("commit-files-focused", of: window)

        try await s.step("Press Space: the current file is cleared") {
            s.user.pressInFocus(" ", [], in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            _ = try s.ui.button("Commit 1 file", in: window, inside: dialog)
        }

        try await s.step("Press Space again: it is ticked again") {
            s.user.pressInFocus(" ", [], in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            _ = try s.ui.button("Commit 2 files", in: window, inside: dialog)
        }

        try await s.step("Press ⇧Tab: the keyboard goes back to the message") {
            s.user.pressInFocus("\t", .shift, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(s.ui.focus(in: window), "NSTextView", "what has the keyboard")
            try requireMessageInSight(in: window, s: s)
        }

        try await s.step("Type the message “\(message)”") {
            s.user.type(message, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let commit = try s.ui.button("Commit 2 files", in: window, inside: dialog)
            try s.check(commit.isEnabled, "Commit enabled", got: "disabled")
        }

        try await s.step("Click Commit 2 files", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try s.ui.button("Commit 2 files", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Commit to", in: window) == nil, "Commit closed", got: "still open")
            let subject = try await s.disk.git(["log", "-1", "--format=%s"], in: repo)
            try ScenarioCheckFailure.requireEqual(subject, message, "the last commit's message")
            let committed = try await s.disk.git(["show", "--name-only", "--format=", "HEAD"], in: repo)
            try ScenarioCheckFailure.requireEqual(committed, "cart.txt\nreceipt.txt", "the committed files")
            let left = try await s.disk.porcelainStatus(of: repo)
            try ScenarioCheckFailure.requireEqual(left, " M notes.txt", "what is left uncommitted")
        }

        let head = try await s.prepare("shop gets a pre-commit hook that prints \(hookLines) lines and fails") {
            let hook = try await s.disk.commonDir(of: repo).appending(path: "hooks/pre-commit")
            let script =
                "#!/bin/sh\ni=1\nwhile [ $i -le \(hookLines) ]; do\n"
                + "  echo \"lint: notes.txt:$i: line too long\" >&2\n  i=$((i + 1))\ndone\nexit 1\n"
            try Data(script.utf8).write(to: hook)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: hook.path(percentEncoded: false)
            )
            return try await s.disk.hash(in: repo)
        }

        try await s.step("Press ⌘K (Commit…): notes.txt is left") {
            try s.user.press("k", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            _ = try s.ui.button("Commit 1 file", in: window, inside: dialog)
        }
        try await s.step("Type “Note the receipt”") {
            s.user.type("Note the receipt", in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let commit = try s.ui.button("Commit 1 file", in: window, inside: dialog)
            try s.check(commit.isEnabled, "Commit enabled", got: "disabled")
        }
        try await s.step("Click Commit 1 file: the hook fails", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try s.ui.button("Commit 1 file", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            _ = try s.ui.label("git commit exited with 1. Nothing was committed.", in: window, inside: dialog)
            _ = try s.ui.label("\(hookLines - 8) more lines", in: window, inside: dialog)
            _ = try s.ui.button("Show all", in: window, inside: dialog)
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), head, "HEAD")
        }
        await s.shot("commit-hook-failed", of: window)

        try await s.step("Click Show all") {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try s.ui.button("Show all", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            // Every line shows: the row under them goes, Copy stays in the box's corner.
            let folded = s.ui.labels("\(hookLines - 8) more lines", in: window)
            try s.check(folded.isEmpty, "no “more lines” row", got: "still there")
            try UIProbe.revealWhole(try s.ui.button("Copy", in: window, inside: dialog), "Copy")
        }
        await s.shot("commit-hook-all-lines", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Commit to", in: window) == nil, "Commit closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), head, "HEAD")
        }
        try await slowHook(repo: repo, window: window, s: s)
    }

    /// A pre-commit hook that takes its time: Esc and Cancel wait for the commit, which then closes the window.
    private static func slowHook(repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        let subject = "Note the receipt"
        let gate = try await s.prepare("shop's pre-commit hook waits until the scenario lets it go") {
            let hooks = try await s.disk.commonDir(of: repo).appending(path: "hooks")
            let gate = hooks.appending(path: "gate")
            let script = "#!/bin/sh\nwhile [ ! -f '\(gate.path(percentEncoded: false))' ]; do sleep 0.05; done\n"
            let hook = hooks.appending(path: "pre-commit")
            try Data(script.utf8).write(to: hook)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: hook.path(percentEncoded: false)
            )
            return gate
        }
        try await s.step("Press ⌘K (Commit…)") {
            try s.user.press("k", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog("Commit to", in: window)
        }
        try await s.step("Select the message with ⌘A and type “\(subject)”") {
            try s.user.press("a", .command, in: window)
            s.user.type(subject, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.check(try s.ui.button("Commit 1 file", in: window, inside: dialog).isEnabled, "Commit on", got: "off")
        }
        try await s.step("Click Commit 1 file and press Esc at once") {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try s.ui.button("Commit 1 file", in: window, inside: dialog))
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let cancel = try s.ui.button("Cancel", in: window, inside: dialog)
            try s.check(!cancel.isEnabled, "Cancel off while git commits", got: "on")
        }
        try await s.step("Press Esc again while the hook runs") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            _ = try s.ui.requireDialog("Commit to", in: window)
        }
        try await s.step("Let the hook finish", within: .seconds(30)) {
            try Data().write(to: gate)
        } expect: {
            try s.check(s.ui.dialog("Commit to", in: window) == nil, "Commit closed", got: "still open")
            let last = try await s.disk.git(["log", "-1", "--format=%s"], in: repo)
            try ScenarioCheckFailure.requireEqual(last, subject, "the last commit's message")
        }
    }

    /// Fails unless the message's box, which has the keyboard, is in sight whole.
    private static func requireMessageInSight(in window: NSWindow, s: ScenarioContext) throws {
        let message = try s.found(
            window.firstResponder as? NSTextView,
            "the message focused",
            got: s.ui.focus(in: window)
        )
        let box = try s.found(message.enclosingScrollView, "the message's box")
        try UIProbe.requireWhole(box, "the message's box")
    }

    /// The row of `file` in the file tree of the Commit window, scrolled into sight or not.
    static func fileRow(_ file: String, in dialog: DialogView, s: ScenarioContext) throws -> NSView {
        try s.found(
            UIProbe.subtree(dialog).first { $0.accessibilityRole() == .checkBox && $0.accessibilityLabel() == file },
            "the row of \(file) in the file tree"
        )
    }

    /// What VoiceOver reads of the box of `file`: 1 ticked, 0 clear.
    static func tick(of file: String, in dialog: DialogView, s: ScenarioContext) throws -> Int {
        let value = try fileRow(file, in: dialog, s: s).accessibilityValue()
        return try s.found(value as? Int, "a value of the box of \(file)", got: "\(String(describing: value))")
    }
}
#endif
