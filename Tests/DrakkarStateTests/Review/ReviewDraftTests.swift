import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Observation
import Synchronization
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review note drafts", .hangGuard)
struct ReviewDraftTests {
    /// A project on the fakes with `fix` open in Review; the harness is kept for the review's weak links.
    private struct Reviewed {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
        let workspace: WorkspaceModel
    }

    private func reviewed() async throws -> Reviewed {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py"), modifiedDiff("b.py")]
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let workspace = try #require(project.workspaces.first { $0.folderName == "fix" })
        review.review(workspace)
        #expect(await eventually { !review.isLoading && review.selection != nil })
        return Reviewed(harness: harness, project: project, review: review, workspace: workspace)
    }

    private func draft(_ text: String, line: Int = 2, note: LineNote? = nil) -> NoteDraft {
        NoteDraft(place: NoteDraft.Place(line: line, onRemovedLine: false, rowText: "new", note: note), text: text)
    }

    @Test("A draft is kept per copy and file until it is discarded")
    func keptPerCopyAndFile() async throws {
        let setup = try await reviewed()
        let (harness, project, review, workspace) = (setup.harness, setup.project, setup.review, setup.workspace)
        try withExtendedLifetime(harness) {
            review.notebook.keepDraft(draft("Check the id"), inFile: "a.py")
            #expect(review.notebook.draft(inFile: "a.py")?.text == "Check the id")
            #expect(review.notebook.draft(inFile: "b.py") == nil)
            #expect(review.notebook.drafts.keys.sorted() == ["a.py"])
            review.pick(project.main)
            #expect(review.notebook.drafts.isEmpty)
            review.pick(workspace)
            let kept = try #require(review.notebook.draft(inFile: "a.py"))
            #expect(kept.place.line == 2)
            #expect(kept.place.rowText == "new")
            review.notebook.discardDraft(inFile: "a.py")
            #expect(review.notebook.draft(inFile: "a.py") == nil)
            #expect(review.notebook.drafts.isEmpty)
        }
    }

    @Test("An empty editor, or one with the saved note's own text, is no draft")
    func emptyOrUnchangedIsNoDraft() async throws {
        let setup = try await reviewed()
        let (harness, review) = (setup.harness, setup.review)
        withExtendedLifetime(harness) {
            review.notebook.keepDraft(draft("  \n"), inFile: "a.py")
            #expect(review.notebook.draft(inFile: "a.py") == nil)
            let note = review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Why?")
            review.notebook.keepDraft(draft("Why?", note: note), inFile: "a.py")
            #expect(review.notebook.draft(inFile: "a.py") == nil)
            review.notebook.keepDraft(draft("Why not?", note: note), inFile: "a.py")
            #expect(review.notebook.draft(inFile: "a.py")?.text == "Why not?")
            review.notebook.keepDraft(draft("", note: note), inFile: "a.py")
            #expect(review.notebook.drafts.isEmpty)
        }
    }

    @Test("Notes go out without drafts, and Clear notes leaves the drafts")
    func notesLeaveDrafts() async throws {
        let setup = try await reviewed()
        let (harness, review) = (setup.harness, setup.review)
        try withExtendedLifetime(harness) {
            review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Saved")
            review.notebook.keepDraft(draft("Half written"), inFile: "b.py")
            let markdown = try #require(review.notebook.notesMarkdown)
            #expect(markdown.contains("Saved"))
            #expect(!markdown.contains("Half written"))
            review.notebook.clearNotes()
            #expect(review.notebook.notes.isEmpty)
            #expect(review.notebook.draft(inFile: "b.py")?.text == "Half written")
        }
    }

    @Test("Typing into a draft does not change what Review observes; moving it does")
    func typingIsNotObserved() async throws {
        let setup = try await reviewed()
        let (harness, review) = (setup.harness, setup.review)
        withExtendedLifetime(harness) {
            review.notebook.keepDraft(draft("C"), inFile: "a.py")
            let changes = ChangeCount()
            withObservationTracking {
                _ = review.notebook.drafts
            } onChange: {
                changes.value.withLock { $0 += 1 }
            }
            review.notebook.keepDraft(draft("Check"), inFile: "a.py")
            #expect(changes.value.withLock { $0 } == 0)
            #expect(review.notebook.draft(inFile: "a.py")?.text == "Check")
            review.notebook.keepDraft(draft("Check", line: 1), inFile: "a.py")
            #expect(changes.value.withLock { $0 } == 1)
        }
    }

    @Test("A note sent while it was edited comes back as it was, with the new text and a new id")
    func restoredNote() async throws {
        let setup = try await reviewed()
        let (harness, review) = (setup.harness, setup.review)
        try withExtendedLifetime(harness) {
            let sent = LineNote(
                note: ReviewNote(
                    path: "a.py",
                    line: 4,
                    code: "",
                    text: "Why?",
                    endLine: 6,
                    block: "```py\nold\n```"
                ),
                onRemovedLine: true,
                rowLine: 5
            )
            #expect(review.notebook.restoreNote(sent, text: "  ") == nil)
            let restored = try #require(review.notebook.restoreNote(sent, text: " Why not? \n"))
            #expect(restored.id != sent.id)
            #expect(restored.note.text == "Why not?")
            #expect(review.notebook.notes == [restored])
            let kept = try #require(review.notebook.notes.first)
            #expect(kept.note.line == 4)
            #expect(kept.note.endLine == 6)
            #expect(kept.note.block == "```py\nold\n```")
            #expect(kept.onRemovedLine)
            #expect(kept.rowLine == 5)
        }
    }

    @Test("Deleting the copy forgets its drafts")
    func forgottenWithCopy() async throws {
        let setup = try await reviewed()
        let (harness, project, review, workspace) = (setup.harness, setup.project, setup.review, setup.workspace)
        withExtendedLifetime(harness) {
            review.notebook.keepDraft(draft("Check the id"), inFile: "a.py")
            review.pick(project.main)
            review.forget(copyAt: workspace.path)
            review.pick(workspace)
            #expect(review.notebook.draft(inFile: "a.py") == nil)
            #expect(review.notebook.drafts.isEmpty)
        }
    }
}

/// Counts observation callbacks, which may come from any thread.
private final class ChangeCount: Sendable {
    let value = Mutex(0)
}
