#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Files' Merge… with the version on disk: the agent rewrites three lines you edited, one line only you edited and
/// one only it rewrote.
///
/// Show difference opens Merge… tagged `changed on disk` with the places only one side changed already taken; » ×
/// takes yours in the first conflict, « × the agent's in the second, and Apply anyway writes the Result, the third
/// conflict's lines from before the agent changed them. A second write of the agent while Merge… is open is not
/// overwritten by Apply: the Result stays in the tab under the banner, and Cancel leaves both as they are. Close
/// Window twice asks Save changes? once, and Esc keeps the window.
enum FilesCompareScenario {
    static let file = "notes.txt"
    static let typed = "hello "
    static let lines = (1...13).map { "line \($0)" }
    /// The lines both you and the agent change, each its own way: three conflicts.
    static let both = [0, 6, 12]
    /// The line only you change.
    static let mineOnly = 3
    /// The line only the agent rewrites.
    static let theirsOnly = 9
    static let base = text(lines)
    /// Yours: the typed words before each line you change.
    static let mine = text(edited(mine: both + [mineOnly]))
    /// The agent's version: its lines, rewritten.
    static let theirs = text(edited(theirs: both + [theirsOnly]))
    /// The Result as Merge… opens: the changes only one side made taken, the conflicts' lines as before.
    static let opened = text(edited(mine: [mineOnly], theirs: [theirsOnly]))
    /// What Apply writes: yours in the first conflict, the agent's in the second, the third as before.
    static let applied = text(edited(mine: [both[0], mineOnly], theirs: [both[1], theirsOnly]))
    /// The tab after typing once more at its start.
    static let again = typed + applied
    /// The agent's second write: the last line rewritten once more.
    static let second = text(edited(mine: [both[0], mineOnly], theirs: [both[1], theirsOnly], again: [both[2]]))
    /// The Result of the second Merge…: your new words and the agent's second write, neither in the other's way.
    static let merged = typed + second
    /// The agent's third write, while the second Merge… is open.
    static let third = second.replacingOccurrences(of: "line 5\n", with: "line 5, rewritten\n")

    private static func text(_ lines: [String]) -> String {
        lines.joined(separator: "\n") + "\n"
    }

    /// The lines with `mine` typed over, `theirs` rewritten and `again` rewritten once more.
    private static func edited(mine: [Int] = [], theirs: [Int] = [], again: [Int] = []) -> [String] {
        lines.enumerated().map { index, line in
            if again.contains(index) { return line + ", rewritten again" }
            if theirs.contains(index) { return line + ", rewritten" }
            return mine.contains(index) ? typed + line : line
        }
    }

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/FilesWorkArea.swift",
            "Sources/DrakkarUI/Files/MergeEditor.swift",
            "Sources/DrakkarUI/Files/MergeEditorBody.swift",
            "Sources/DrakkarUI/Files/MergeEditorCanvas.swift",
            "Sources/DrakkarUI/Files/MergeEditorCanvas+Drawing.swift",
            "Sources/DrakkarUI/Files/MergeEditorToolbar.swift",
            "Sources/DrakkarUI/Files/MergeEditorHeader.swift",
            "Sources/DrakkarState/Files/MergeEditorModel+Ribbons.swift",
            "Sources/DrakkarState/Files/SharedEnds.swift",
            "Sources/DrakkarUI/Files/MergeControls.swift",
            "Sources/DrakkarUI/Files/FilesBars.swift",
            "Sources/DrakkarUI/Files/FilesControls.swift",
            "Sources/DrakkarState/Files/FilesStore+Documents.swift",
            "Sources/DrakkarUI/Files/UnsavedDialog.swift",
            "Sources/DrakkarUI/Files/FilesWorkAreaProvider.swift"
        ),
        summary:
            "Files: the agent rewrites lines you edited; Show difference opens Merge… changed on disk with the "
            + "one-side changes taken, Apply anyway writes the picks, a write meanwhile is not overwritten, Cancel "
            + "keeps; ⇧⌘W twice asks Save changes? once, Esc keeps the window"
    ) { s in
        let repo = try await s.prepare("Make shop with \(file)") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add \(file)", writing: [file: base], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let mode = try s.ui.files(of: project)
        try await edit(mode: mode, project: project, window: window, s: s)

        try await s.prepare("The agent rewrites lines 1, 7, 10 and 13 of \(file) on disk") {
            try s.disk.write(theirs, to: file, in: repo)
        }
        try await openMerge(expecting: opened, summary: "3 conflicts left", mode: mode, window: window, s: s)
        await s.shot("disk-merge", of: window)
        try await pickSides(window: window, s: s)
        try await applyAnyway(repo: repo, mode: mode, window: window, s: s)
        try await writeWhileOpen(repo: repo, mode: mode, window: window, s: s)
        try await closeTwice(window: window, s: s)
    }

    /// Closes the window twice with the tab's edits not on disk: the question is asked once, and Esc keeps the
    /// window.
    private static func closeTwice(window: NSWindow, s: ScenarioContext) async throws {
        let question = "Save changes?"
        try await s.step("Press ⇧⌘W (Close Window)") {
            try s.user.press("w", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.requireDialog(question, in: window)
        }
        try await s.step("Press ⇧⌘W again") {
            try s.user.press("w", [.command, .shift], in: window)
        } expect: {
            let shown = s.ui.views(in: window).count { ($0 as? NSTextField)?.stringValue == question }
            try ScenarioCheckFailure.requireEqual(shown, 1, "the questions “\(question)”")
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question closed", got: "still open")
            try s.check(window.isVisible, "the window open", got: "closed")
        }
    }

    /// Opens a Claude tab, so the agent changes the file, then types into the file in Files.
    private static func edit(mode: FilesStore, project: ProjectStore, window: NSWindow, s: ScenarioContext)
        async throws
    {
        let newAgentTab = "New \(AgentKind.defaultAgent.name.capitalized) Tab"
        try await s.step("Choose File › \(newAgentTab)", within: .seconds(30)) {
            try s.user.choose("File", newAgentTab, in: window)
        } expect: {
            _ = try s.runningClaude(in: project)
        }

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            try s.check(
                project.viewState.mode == .workspaces && project.viewState.isFilesPanelShown,
                "the Files panel",
                got: "\(project.viewState.mode)"
            )
            _ = try s.ui.treeRow(file, in: window)
        }

        try await s.step("Click \(file) in the tree") {
            try s.user.press(try s.ui.treeRow(file, in: window))
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, base, "the editor's text")
        }

        try await s.pressReturnIntoEditor(in: window)

        try await s.step("Type “\(typed)” at the start of lines 1, 4, 7 and 13, going down with ↓ and ⌘←") {
            s.user.type(typed, in: window)
            for down in [3, 3, 6] {
                for _ in 0..<down { s.user.pressInFocus(String(Arrow.down), [], in: window) }
                s.user.pressInFocus(String(Arrow.left), .command, in: window)
                s.user.type(typed, in: window)
            }
        } expect: {
            let active = try s.found(mode.active, "the open file")
            try ScenarioCheckFailure.requireEqual(active.buffer, mine, "the text the store holds")
            try s.check(active.isDirty, "unsaved edits", got: "\(active.saveState)")
        }
    }

    /// Waits for the banner and clicks Show difference: Merge… opens over the window with `result` and `summary`.
    private static func openMerge(
        expecting result: String,
        summary: String,
        mode: FilesStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Wait for the banner over the editor") {
        } expect: {
            _ = try s.ui.button("Show difference", in: window)
        }

        let agent = AgentKind.defaultAgent
        try await s.step("Click Show difference") {
            try s.user.press(try s.ui.button("Show difference", in: window))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            let labels = ["changed on disk", "You", "not saved", "Result", "your tab after Apply", agent.name]
            for label in labels + [agent.mark] {
                _ = try s.ui.label(label, in: window, inside: editor)
            }
            let age = UIProbe.subtree(editor).compactMap { $0 as? NSTextField }.first {
                UIProbe.isOnScreen($0) && $0.stringValue.hasPrefix("on disk, ") && $0.stringValue.hasSuffix(" ago")
            }
            _ = try s.found(age, "“on disk, … ago” over the agent's column")
            _ = try s.ui.label(summary, in: window, inside: editor)
            try ScenarioCheckFailure.requireEqual(try s.ui.mergeResult(in: editor), result, "the Result")
            let active = try s.found(mode.active, "the open file")
            try s.check(active.diskMerge != nil, "Merge… on the tab", got: "none")
            try s.check((try? s.ui.button("Show difference", in: window)) == nil, "the banner hidden", got: "shown")
        }
    }

    /// Takes yours in the first conflict with `»` and `×`, the agent's in the second with `«` and `×`.
    private static func pickSides(window: NSWindow, s: ScenarioContext) async throws {
        let yours = text(edited(mine: [both[0], mineOnly], theirs: [theirsOnly]))
        let picks = [
            Pick(what: "» of the first conflict", label: "Accept into Result", right: false, result: yours, left: 3),
            Pick(what: "× of the first conflict's right side", label: "Ignore", right: true, result: yours, left: 2),
            Pick(what: "« of the second conflict", label: "Accept into Result", right: true, result: applied, left: 2),
            Pick(what: "× of the second conflict's left side", label: "Ignore", right: false, result: applied, left: 1),
        ]
        for pick in picks {
            try await s.step("Click \(pick.what)") {
                let editor = try s.ui.requireDialog("Merge \(file)", in: window)
                try s.user.press(try gutterButton(pick.label, right: pick.right, in: editor, s: s))
            } expect: {
                let editor = try s.ui.requireDialog("Merge \(file)", in: window)
                try ScenarioCheckFailure.requireEqual(try s.ui.mergeResult(in: editor), pick.result, "the Result")
                let summary = plural(pick.left, "conflict") + " left"
                _ = try s.ui.label(summary, in: window, inside: editor)
                // The gutters are made anew with each pick and laid out on the next pass.
                _ = try gutterButton("Ignore", right: true, in: editor, s: s)
            }
        }
        await s.shot("disk-merge-picked", of: window)
    }

    /// Apply asks about the conflict left; Apply anyway writes the Result and the banner goes.
    private static func applyAnyway(repo: URL, mode: FilesStore, window: NSWindow, s: ScenarioContext) async throws {
        let question = "Apply with 1 unresolved conflict?"
        let agent = AgentKind.defaultAgent.name
        try await s.step("Click Apply") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try s.ui.button("Apply", in: window, inside: editor))
        } expect: {
            let ask = try s.ui.requireDialog(question, in: window)
            let note = "Where nothing was picked, the Result keeps the lines from before \(agent) changed them."
            _ = try s.ui.label(note, in: window, inside: ask)
        }

        try await s.step("Click Apply anyway") {
            let ask = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Apply anyway", in: window, inside: ask))
        } expect: {
            try s.check(s.ui.dialog("Merge \(file)", in: window) == nil, "Merge… closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), applied, "\(file) on disk")
            let active = try s.found(mode.active, "the open file")
            try s.check(active.diskMerge == nil, "Merge… off the tab", got: "still on")
            try s.check(active.conflict == nil, "the banner gone", got: "still there")
            try s.check(!active.isDirty && active.saveState == .saved, "saved", got: "\(active.saveState)")
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, applied, "the editor's text")
        }
    }

    /// The agent writes twice, the second time while Merge… is open: Apply leaves its write on disk and the Result
    /// in the tab under the banner; Merge… opened again and cancelled leaves both.
    private static func writeWhileOpen(repo: URL, mode: FilesStore, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Go to the start of the file with ⌘↑ and type “\(typed)”") {
            try s.user.focus(try s.ui.editorText(in: window))
            s.user.pressInFocus(String(Arrow.up), .command, in: window)
            s.user.type(typed, in: window)
        } expect: {
            let active = try s.found(mode.active, "the open file")
            try ScenarioCheckFailure.requireEqual(active.buffer, again, "the text the store holds")
        }

        try await s.prepare("The agent rewrites line 13 of \(file) once more") {
            try s.disk.write(second, to: file, in: repo)
        }
        try await openMerge(expecting: merged, summary: "All changes resolved", mode: mode, window: window, s: s)

        try await s.prepare("While Merge… is open, the agent rewrites line 5 of \(file)") {
            try s.disk.write(third, to: file, in: repo)
        }

        try await s.step("Wait for the store to see the write") {
        } expect: {
            let active = try s.found(mode.active, "the open file")
            try ScenarioCheckFailure.requireEqual(active.conflict?.text, third, "the version on disk the tab knows")
            _ = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.check(active.diskMerge != nil, "Merge… still on the tab", got: "closed")
        }

        try await s.step("Click Apply") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try s.ui.button("Apply", in: window, inside: editor))
        } expect: {
            try s.check(s.ui.dialog("Merge \(file)", in: window) == nil, "Merge… closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), third, "\(file) on disk")
            let active = try s.found(mode.active, "the open file")
            try ScenarioCheckFailure.requireEqual(active.buffer, merged, "the text the tab holds")
            try ScenarioCheckFailure.requireEqual(active.conflict?.text, third, "the version on the banner")
            try s.check(active.isDirty, "edits not on disk", got: "\(active.saveState)")
            _ = try s.ui.button("Show difference", in: window)
        }

        let result = merged.replacingOccurrences(of: "line 5\n", with: "line 5, rewritten\n")
        try await openMerge(expecting: result, summary: "All changes resolved", mode: mode, window: window, s: s)

        try await s.step("Click Cancel") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: editor))
        } expect: {
            try s.check(s.ui.dialog("Merge \(file)", in: window) == nil, "Merge… closed", got: "still open")
            let active = try s.found(mode.active, "the open file")
            try s.check(active.diskMerge == nil, "Merge… off the tab", got: "still on")
            try ScenarioCheckFailure.requireEqual(active.buffer, merged, "the text the tab holds")
            try ScenarioCheckFailure.requireEqual(active.conflict?.text, third, "the version on the banner")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), third, "\(file) on disk")
            _ = try s.ui.button("Show difference", in: window)
        }
    }

    /// A press in Merge…'s gutters: the button, and the Result and the conflicts left after it.
    private struct Pick {
        var what: String
        var label: String
        var right: Bool
        var result: String
        var left: Int
    }

    /// The topmost button VoiceOver calls `label` in Merge…'s left or right gutter.
    private static func gutterButton(_ label: String, right: Bool, in editor: NSView, s: ScenarioContext) throws
        -> NSView
    {
        let middle = editor.convert(NSPoint(x: editor.bounds.midX, y: 0), to: nil).x
        let buttons = UIProbe.subtree(editor).filter { view in
            view is NSControl && UIProbe.isOnScreen(view) && view.accessibilityLabel() == label
                && (view.convert(view.bounds, to: nil).midX > middle) == right
        }
        // Window coordinates grow upwards.
        let top = buttons.max { $0.convert($0.bounds, to: nil).midY < $1.convert($1.bounds, to: nil).midY }
        let labels = UIProbe.subtree(editor).compactMap { ($0 as? NSControl)?.accessibilityLabel() }
        return try s.found(
            top,
            "“\(label)” in the \(right ? "right" : "left") gutter",
            got: labels.joined(separator: " | ")
        )
    }
}
#endif
