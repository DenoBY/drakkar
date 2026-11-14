#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// The Files editor in a project with `.editorconfig`: a file opens with the indentation it asks for, not the
/// guessed one; a save trims line ends and adds the final line break, on disk and on screen, the caret and its line
/// staying; one ⌘Z takes back the cleanup and what was typed before it and the next autosave leaves it so, one ⇧⌘Z
/// brings both; a step typed after a cleanup goes on its own.
enum FilesEditorConfigScenario {
    static let config = """
        root = true

        [*]
        indent_style = space
        indent_size = 2
        insert_final_newline = true
        trim_trailing_whitespace = true
        """
    static let notes = "notes.txt"
    static let code = "code.py"
    static let notesText = "first  \nsecond  \nlast"
    static let files = [".editorconfig": config, notes: notesText, code: "def f():\n    pass\n"]

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarCore/Files/EditorConfig.swift",
            "Sources/DrakkarCore/Files/EditorConfigMask.swift",
            "Sources/DrakkarCore/Files/TextCleanup.swift",
            "Sources/DrakkarServices/Files/EditorConfigFiles.swift",
            "Sources/DrakkarState/Files/TextFormat.swift",
            "Sources/DrakkarState/Files/FilesStore+Documents.swift",
            "Sources/DrakkarUI/Files/EditorPane.swift",
            "Sources/DrakkarUI/Files/EditorUndoManager.swift",
        ),
        summary:
            ".editorconfig: indentation on opening; a save trims line ends and adds the final line break, the caret "
            + "and its line staying; one ⌘Z takes it back with the typing before it, one ⇧⌘Z brings both"
    ) { s in
        let repo = try await s.prepare("Make shop with .editorconfig, \(notes) without a final line break, \(code)") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add the shop", writing: files, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let mode = try s.ui.files(of: project)

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.treeRow(code, in: window)
        }

        try await s.step("Click \(code), indented with four spaces") {
            try s.user.press(try s.ui.treeRow(code, in: window))
        } expect: {
            let active = try s.found(mode.active, "a file open in the editor")
            try ScenarioCheckFailure.requireEqual(active.path, code, "the open file")
            try ScenarioCheckFailure.requireEqual(
                active.format.summary,
                "UTF-8 · LF · 2 spaces",
                "the status bar's words, from .editorconfig"
            )
        }

        try await s.step("Click \(notes)") {
            try s.user.press(try s.ui.treeRow(notes, in: window))
        } expect: {
            let active = try s.found(mode.active, "a file open in the editor")
            try ScenarioCheckFailure.requireEqual(active.path, notes, "the open file")
            try ScenarioCheckFailure.requireEqual(
                try s.ui.editorText(in: window).string,
                notesText,
                "the editor's text"
            )
        }

        try await s.step("Press Return to go into the editor") {
            s.user.type("\n", in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(window.firstResponder === editor, "the editor focused", got: s.ui.focus(in: window))
        }

        let typed = "x" + notesText
        let cleaned = "xfirst  \nsecond\nlast\n"
        try await s.step("Type “x” at the start of the first line") {
            s.user.type("x", in: window)
            s.user.endEvent()
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, typed, "the editor's text")
            try s.check(editor.undoManager?.groupingLevel == 0, "what was typed its own undo step", got: "still open")
        }

        try await s.step("Press ⌘S") {
            try s.user.press("s", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.disk.read(notes, in: repo), cleaned, "\(notes) on disk")
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, cleaned, "the editor's text")
            try ScenarioCheckFailure.requireEqual(
                editor.selectedRange(),
                NSRange(location: 1, length: 0),
                "the caret, right after what was typed"
            )
            let active = try s.found(mode.active, "the open file")
            try s.check(!active.isDirty && active.saveState == .saved, "saved", got: "\(active.saveState)")
        }
        await s.shot("cleaned", of: window)

        try await s.step("Press ⌘Z: the cleanup goes with what was typed, and the autosave after it leaves the text so")
        {
            try s.user.press("z", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.editorText(in: window).string,
                notesText,
                "the editor's text"
            )
            try ScenarioCheckFailure.requireEqual(try s.disk.read(notes, in: repo), notesText, "\(notes) on disk")
            let active = try s.found(mode.active, "the open file")
            try ScenarioCheckFailure.requireEqual(active.buffer, notesText, "the text the store holds")
            try s.check(!active.isDirty && active.saveState == .saved, "saved", got: "\(active.saveState)")
        }

        try await s.step("Press ⇧⌘Z: both come back at once") {
            try s.user.press("Z", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.ui.editorText(in: window).string, cleaned, "the editor's text")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(notes, in: repo), cleaned, "\(notes) on disk")
            let active = try s.found(mode.active, "the open file")
            try ScenarioCheckFailure.requireEqual(active.buffer, cleaned, "the text the store holds")
        }

        try await s.step("Press ⌘→ to go to the end of the first line") {
            s.user.pressInFocus(String(Arrow.right), .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.editorText(in: window).selectedRange(),
                NSRange(location: 8, length: 0),
                "the caret at the end of the first line"
            )
        }

        let spaced = "xfirst    \nsecond\nlast\n"
        try await s.step("Type two spaces") {
            s.user.type("  ", in: window)
            s.user.endEvent()
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, spaced, "the editor's text")
            try s.check(editor.undoManager?.groupingLevel == 0, "what was typed its own undo step", got: "still open")
        }

        try await s.step("Press ⌘S: the line with the caret keeps its spaces") {
            try s.user.press("s", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.disk.read(notes, in: repo), spaced, "\(notes) on disk")
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, spaced, "the editor's text")
            try ScenarioCheckFailure.requireEqual(
                editor.selectedRange(),
                NSRange(location: 10, length: 0),
                "the caret, after the spaces its line keeps"
            )
        }

        try await s.step("Press ⌘Z: only the spaces typed after the cleanup go") {
            try s.user.press("z", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.ui.editorText(in: window).string, cleaned, "the editor's text")
        }

        try await s.step("Press ⌘Z again: the cleanup and what was typed before it go") {
            try s.user.press("z", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.editorText(in: window).string,
                notesText,
                "the editor's text"
            )
        }
    }
}
#endif
