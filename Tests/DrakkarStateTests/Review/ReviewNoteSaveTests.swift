import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Saving a note being written, and where its draft goes", .hangGuard)
struct ReviewNoteSaveTests {
    /// `fix` open in Review on `a.py` (`one`, then `new` in place of `old`); the harness is kept for the review's
    /// weak links.
    private struct Reviewed {
        let harness: ReviewHarness
        let review: ReviewStore
    }

    private func reviewed() async throws -> Reviewed {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py")]
        repository.fileText = "one\nnew\n"
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let workspace = try #require(project.workspaces.first { $0.folderName == "fix" })
        review.review(workspace)
        #expect(await eventually { !review.isLoading && review.selection != nil })
        return Reviewed(harness: harness, review: review)
    }

    private func place(line: Int, rowText: String? = nil, note: LineNote? = nil) -> NoteDraft.Place {
        NoteDraft.Place(line: line, onRemovedLine: false, rowText: rowText, note: note)
    }

    @Test("A new note on a line quotes the row's text, else the file's line")
    func newOnLine() async throws {
        let setup = try await reviewed()
        let notebook = setup.review.notebook
        let lines = ["one", "new"]
        #expect(!notebook.save("Why?", at: place(line: 2), inFile: "a.py", newFileLines: lines))
        #expect(!notebook.save("And this?", at: place(line: 1, rowText: "row"), inFile: "a.py", newFileLines: lines))
        notebook.save("Past the end", at: place(line: 9), inFile: "a.py", newFileLines: lines)
        #expect(notebook.notes.map(\.note.code) == ["new", "row", ""])
        #expect(notebook.notes.map(\.note.line) == [2, 1, 9])
        #expect(notebook.notes.allSatisfy { $0.note.path == "a.py" })
        withExtendedLifetime(setup.harness) {}
    }

    @Test("A new note on a range covers its rows and says so")
    func newOnRange() async throws {
        let setup = try await reviewed()
        let notebook = setup.review.notebook
        let excerpt = DiffExcerpt(
            path: "a.py",
            rows: [
                DiffExcerpt.Row(kind: .context, text: "one", line: 1),
                DiffExcerpt.Row(kind: .added, text: "new", line: 2),
            ]
        )
        var range = place(line: 2)
        range.range = NoteRange(excerpt: excerpt, block: "one\nnew")
        #expect(notebook.save("Both", at: range, inFile: "a.py", newFileLines: nil))
        let note = try #require(notebook.notes.first)
        #expect(note.note.line == 1)
        #expect(note.note.endLine == 2)
        #expect(note.note.block == "one\nnew")
        withExtendedLifetime(setup.harness) {}
    }

    @Test("An edit changes the saved note; one sent or cleared meanwhile comes back under its row now")
    func edit() async throws {
        let setup = try await reviewed()
        let notebook = setup.review.notebook
        let saved = try #require(
            notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Why?")
        )
        notebook.save("Why new?", at: place(line: 2, note: saved), inFile: "a.py", newFileLines: nil)
        #expect(notebook.notes.map(\.id) == [saved.id])
        #expect(notebook.notes.first?.note.text == "Why new?")
        notebook.clearNotes()
        notebook.save("Back", at: place(line: 1, note: saved), inFile: "a.py", newFileLines: nil)
        let restored = try #require(notebook.notes.first)
        #expect(notebook.notes.count == 1)
        #expect(restored.id != saved.id)
        #expect(restored.note.text == "Back")
        #expect(restored.note.line == 1)
        #expect(restored.rowLine == 1)
        #expect(restored.note.code == "new")
        withExtendedLifetime(setup.harness) {}
    }

    @Test("A draft follows the saved note it edits and is outdated with it; a new one keeps off noted lines")
    func settleAndOutdated() async throws {
        let setup = try await reviewed()
        let (harness, review) = (setup.harness, setup.review)
        let notebook = review.notebook
        let saved = try #require(
            notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Why?")
        )
        let editing = place(line: 2, note: saved)
        #expect(notebook.outdatedNote(of: editing) == nil)
        #expect(notebook.outdatedNote(of: place(line: 2)) == nil)

        harness.git.state.withLock { $0.fileText = "zero\none\nnew\n" }
        review.reload()
        #expect(await eventually { notebook.notes.first?.rowLine == 3 })
        let selection = try #require(review.selection)
        let document = DiffDocument(diff: selection.diff, newFileLines: selection.newFileLines)
        #expect(notebook.settle(editing, inFile: "a.py", in: document).lineID == .new(3))
        let fresh = notebook.settle(place(line: 3, rowText: "new"), inFile: "a.py", in: document)
        #expect(fresh.lineID != .new(3))

        harness.git.state.withLock { $0.fileText = "zero\none\n" }
        review.reload()
        #expect(await eventually { notebook.notes.first?.isOutdated == true })
        #expect(notebook.outdatedNote(of: editing)?.id == saved.id)
        withExtendedLifetime(harness) {}
    }
}
