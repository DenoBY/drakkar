#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A note written in Review is kept in Drakkar's data folder and moves with its code.
///
/// Closing the project and opening it again shows it under its line, and when an agent writes lines above
/// that line the note moves with it. When the agent rewrites the noted line the note stays, marked `line changed` with the code it was
/// written on; when the agent reverts the file, the file stays listed for the note, its fold opened.
enum ReviewNotesKeptScenario {
    static let file = "app.py"
    static let committed = "alpha\nbeta\ngamma\ndelta\n"
    static let noted = "gamma(1)"
    static let edited = "alpha\nbeta\n\(noted)\ndelta\n"
    static let agentWrite = "zero\nhalf\nalpha\nbeta\n\(noted)\ndelta\n"
    static let rewritten = "gamma(2)"
    static let agentRewrite = "zero\nhalf\nalpha\nbeta\n\(rewritten)\ndelta\n"
    static let text = "Why one"

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Review/",
            "Sources/DrakkarCore/Review/",
            "Sources/DrakkarModel/Storage/ReviewNotesStorage.swift",
            "Sources/DrakkarModel/Storage/ListChange.swift",
            "Sources/DrakkarProtocol/Storage/",
            "Sources/DrakkarHost/Storage/",
            "Sources/DrakkarState/Review/Notes/ReviewNotebook+Kept.swift",
            "Sources/DrakkarState/Review/Notes/ReviewNotebook+Drafts.swift",
            "Sources/DrakkarUI/Review/ReviewDiffTabView.swift",
            "Sources/DrakkarUI/Review/ReviewDiffTabView+Notes.swift",
            "Sources/DrakkarUI/Review/ReviewFooter.swift",
            "Sources/DrakkarState/Review/Notes/NoteDraftPlacement.swift",
            "Sources/DrakkarUI/Review/ReviewNoteViews.swift",
            "Sources/DrakkarUI/Review/ChangedCodeView.swift",
            "Sources/DrakkarUI/Diff/DiffGutterView.swift",
        ),
        summary: "A Review note is there after the project closes and opens again, moves with its code and outlives it"
    ) { s in
        let repo = try await s.prepare("Make shop with \(file), then change its third line, uncommitted") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add \(file)", writing: [file: committed], in: repo)
            try s.disk.write(edited, to: file, in: repo)
            return repo
        }
        var window = try await s.openProject(repo)
        try await openFile(in: window, s: s)

        try await s.step("Click the line number of \(noted)") {
            let diff = try s.ui.diffView(in: window)
            let scroll = try ReviewWideLineScenario.scrollView(of: diff)
            let document = try s.found(scroll.documentView, "the diff's rows")
            let y = try ReviewWideLineScenario.middle(of: noted, in: diff)
            try s.user.click(at: document.convert(NSPoint(x: 40, y: y), to: nil), in: window)
        } expect: {
            let editor = try editor(in: window, s: s)
            let focused = (window.firstResponder as? NSView)?.isDescendant(of: editor) == true
            try s.check(focused, "the note editor taking the keyboard", got: "\(s.ui.focus(in: window)) focused")
        }

        try await s.step("Type “\(text)”") {
            s.user.type(text, in: window)
        } expect: {
            let field = UIProbe.subtree(try editor(in: window, s: s)).lazy.compactMap { $0 as? NSTextView }.first
            try ScenarioCheckFailure.requireEqual(field?.string, text, "the note's text")
        }

        try await s.step("Press Save") {
            try s.user.press(try s.ui.button("Save", in: window, inside: try editor(in: window, s: s)))
        } expect: {
            try requireNote(on: 3, in: window, repo: repo, s: s)
        }

        try await s.step("Close shop with the × on its tab") {
            let close = s.ui.views(in: window).compactMap { $0 as? ChromeButton }
                .first { $0.toolTip == "Close project" && !$0.isHiddenOrHasHiddenAncestor }
            try s.user.press(try s.found(close, "the × of shop's tab"))
        } expect: {
            try s.check(s.app.store.appWindows.project(at: repo) == nil, "shop closed", got: "still open")
            let kept = try keptNotes(s: s)
            try s.check(kept.contains(text), "the note in Drakkar's data folder", got: kept.isEmpty ? "no file" : kept)
        }

        window = try await s.openProject(repo)
        try await openFile(in: window, s: s)
        try await s.step("Look at \(file)'s diff") {
        } expect: {
            try requireNote(on: 3, in: window, repo: repo, s: s)
        }
        await s.shot("note-kept", of: window)

        try await s.prepare("An agent writes two lines at the top of \(file)") {
            try s.disk.write(agentWrite, to: file, in: repo)
        }
        try await s.step("Wait for Review to read the agent's write") {
        } expect: {
            let lines = try s.found(try s.ui.diffView(in: window).document?.newFileLines, "the file's lines")
            try s.check(lines.first == "zero", "the agent's lines in the diff", got: lines.first ?? "none")
            try requireNote(on: 5, in: window, repo: repo, s: s)
        }
        await s.shot("note-moved", of: window)

        try await s.prepare("The agent rewrites \(noted) as \(rewritten)") {
            try s.disk.write(agentRewrite, to: file, in: repo)
        }
        try await s.step("Wait for Review to read the rewrite") {
        } expect: {
            try requireOutdatedNote(under: 5, in: window, repo: repo, s: s)
            let line = try s.ui.finishLine(in: window)
            try ScenarioCheckFailure.requireEqual(line.text, "1 note", "the words of the panel's last line")
            try ScenarioCheckFailure.requireEqual(line.hint, "1 note in 1 file · 1 on changed line", "its tooltip")
            // No agent runs on the branch: the notes are only copied.
            let copy = try s.ui.finishButton(in: window).main
            try ScenarioCheckFailure.requireEqual(copy.title, "Copy as markdown", "its button")
        }
        await s.shot("outdated-note", of: window)

        try await s.prepare("The agent reverts \(file) to its commit") {
            try s.disk.write(committed, to: file, in: repo)
        }
        try await s.step("Wait for Review to read the revert") {
        } expect: {
            let lines = try s.found(try s.ui.diffView(in: window).document?.newFileLines, "the file's lines")
            try ScenarioCheckFailure.requireEqual(lines.first, "alpha", "the reverted file in the diff")
            _ = try s.ui.changedFileRow(file, in: window)
            try requireOutdatedNote(under: 3, in: window, repo: repo, s: s)
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.rows.contains { $0.line?.newNumber == 3 }, "line 3 out of its fold", got: "folded")
        }
        await s.shot("outdated-note-reverted", of: window)
    }

    /// Fails unless the review holds the one note, outdated and shown under new line `line` with a ring,
    /// `line changed` and the code it was written on, line 5.
    private static func requireOutdatedNote(
        under line: Int,
        in window: NSWindow,
        repo: URL,
        s: ScenarioContext
    ) throws {
        let project = try s.ui.project(at: repo)
        let review = try s.found(s.app.store.reviews?.store(for: project), "the project's review")
        let notes = review.notebook.notes
        try s.check(
            notes.count == 1 && notes[0].isOutdated && notes[0].rowLine == line && notes[0].note.text == text,
            "one outdated note “\(text)” under line \(line)",
            got: notes.map { "“\($0.note.text)” under \($0.rowLine)\($0.isOutdated ? ", outdated" : "")" }
                .joined(separator: "; ")
        )
        let diff = try s.ui.diffView(in: window)
        try ScenarioCheckFailure.requireEqual(diff.outdatedNoteLines, [.new(line)], "the lines with a ring")
        let saved = s.ui.views(in: window).lazy.compactMap { $0 as? SavedNoteView }
            .first { !$0.isHiddenOrHasHiddenAncestor }
        let changed = try s.found(try s.found(saved, "the saved note on screen").changed, "its line changed caption")
        try ScenarioCheckFailure.requireEqual(changed.caption.stringValue, "line changed", "the note's caption")
        try ScenarioCheckFailure.requireEqual(
            changed.numbers.map(\.stringValue) + changed.code.map(\.stringValue),
            ["5", noted],
            "the quoted code"
        )
    }

    /// Opens Review and the diff of ``file``.
    private static func openFile(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Press ⌘4 (Review)") {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            _ = try s.ui.changedFileRow(file, in: window)
        }
        try await s.step("Click \(file) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(file, in: window))
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.rows.contains { $0.line?.text == noted }, "\(noted) in the diff", got: "not yet")
        }
    }

    private static func editor(in window: NSWindow, s: ScenarioContext) throws -> NoteEditorView {
        try s.found(s.ui.views(in: window).lazy.compactMap { $0 as? NoteEditorView }.first, "the note editor")
    }

    /// Fails unless the review holds the one note, current on new line `line`, and the diff shows it there.
    private static func requireNote(on line: Int, in window: NSWindow, repo: URL, s: ScenarioContext) throws {
        let project = try s.ui.project(at: repo)
        let review = try s.found(s.app.store.reviews?.store(for: project), "the project's review")
        let notes = review.notebook.notes
        try s.check(
            notes.count == 1 && notes[0].note.text == text && notes[0].note.line == line && !notes[0].isOutdated,
            "one note “\(text)” on line \(line)",
            got: notes.map { "“\($0.note.text)” on \($0.note.line)\($0.isOutdated ? ", outdated" : "")" }
                .joined(separator: "; ")
        )
        let diff = try s.ui.diffView(in: window)
        try ScenarioCheckFailure.requireEqual(diff.noteLines, [.new(line)], "the lines the diff shows notes under")
        let saved = s.ui.views(in: window).contains { $0 is SavedNoteView && !$0.isHiddenOrHasHiddenAncestor }
        try s.check(saved, "the saved note on screen", got: "none")
    }

    /// The text of the notes files in the scenario's data folder; empty when there is none.
    private static func keptNotes(s: ScenarioContext) throws -> String {
        let folder = s.root.url.appending(path: "support/review-notes", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return try files.filter { $0.pathExtension == "json" }.map { try String(contentsOf: $0, encoding: .utf8) }
            .joined(separator: "\n")
    }
}
#endif
