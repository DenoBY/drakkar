import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review of a commit from the Git log")
struct ReviewCommitTests {
    private static let hash = "a41c9e2f00"
    private static let shown = Commit(
        hash: hash,
        parents: ["9f00"],
        author: "Novak.J",
        email: "d@drakkar.dev",
        date: Date(timeIntervalSince1970: 0),
        subject: "feat(daemon): ring buffer per session"
    )

    /// Main reviewed on the fakes with `a.py` in the preview tab: `a.py` and `b.py` uncommitted, ``shown``
    /// changing `daemon/session.py` and adding `daemon/ring_buffer.py`.
    private struct Reviewed {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
    }

    private func reviewed() async -> Reviewed? {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py"), modifiedDiff("b.py")]
        repository.commitDiffs[Self.hash] = [modifiedDiff("daemon/session.py"), modifiedDiff("daemon/ring_buffer.py")]
        repository.commitFiles["\(Self.hash):daemon/ring_buffer.py"] = "one\nnew\nthree\n"
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        review.review(project.main)
        guard await review.showsFirstFile() else { return nil }
        return Reviewed(harness: harness, project: project, review: review)
    }

    private func waitFor(_ review: ReviewStore, file: String) async -> Bool {
        // A commit's file is shown once its lines are read; the copy's own files are read by the fakes' disk.
        await eventually {
            !review.isLoading && review.selection?.file.path == file
                && (review.selection?.commit == nil || review.selection?.newFileLines != nil)
        }
    }

    @Test("Open in Review lists the commit's files against its parent, at the file asked for, read-only")
    func opensCommit() async throws {
        let setup = try #require(await reviewed())
        let (harness, project, review) = (setup.harness, setup.project, setup.review)
        review.select("b.py")
        #expect(await waitFor(review, file: "b.py"))
        review.review(project.main, commit: Self.shown, file: "daemon/ring_buffer.py")
        #expect(await waitFor(review, file: "daemon/ring_buffer.py"))
        #expect(project.viewState.isChangesPanelShown)
        #expect(review.shownCommit == Self.shown)
        #expect(review.files.map(\.path) == ["daemon/ring_buffer.py", "daemon/session.py"])
        #expect(review.selection?.commit == Self.hash)
        #expect(review.selection?.newFileLines == ["one", "new", "three"])
        #expect(harness.git.state.withLock { $0.diffTargets }.contains(.commit(Self.hash)))
        // Read-only: no rollback, no block rollback, no Merge or Push, the footer only for notes.
        #expect(review.rollbackable(review.files).isEmpty)
        #expect(!review.rollsBackBlocks)
        #expect(!review.showsFooter)
    }

    @Test("A definition shows in the diff only of a changed file of the copy's own changes")
    func showsChangedFile() async throws {
        let setup = try #require(await reviewed())
        let (project, review) = (setup.project, setup.review)
        let own = try #require(review.changes)
        #expect(own.showsForDefinition("a.py"))
        #expect(!own.showsForDefinition("c.py"))
        review.review(project.main, commit: Self.shown, file: "daemon/ring_buffer.py")
        #expect(await waitFor(review, file: "daemon/ring_buffer.py"))
        let commit = try #require(review.changes)
        #expect(!commit.showsForDefinition("a.py"))
        #expect(!commit.showsForDefinition("daemon/ring_buffer.py"))
    }

    @Test("A file of a merge's parent group opens the commit against that parent; another parent reads it again")
    func opensAgainstParent() async throws {
        let setup = try #require(await reviewed())
        let (harness, project, review) = (setup.harness, setup.project, setup.review)
        review.review(project.main, commit: Self.shown, file: "daemon/session.py", parent: "p2")
        #expect(await waitFor(review, file: "daemon/session.py"))
        #expect(review.shownCommitParent == "p2")
        #expect(harness.git.state.withLock { $0.diffTargets }.contains(.commitAgainst(Self.hash, parent: "p2")))
        review.review(project.main, commit: Self.shown, file: "daemon/session.py")
        #expect(await eventually { review.shownCommitParent == nil && !review.isLoading })
        #expect(harness.git.state.withLock { $0.diffTargets }.last == .commit(Self.hash))
    }

    @Test("× of the chip brings back the copy's changes and comparison; the tab of the commit's file stays")
    func closeRestores() async throws {
        let setup = try #require(await reviewed())
        let (project, review) = (setup.project, setup.review)
        review.select("b.py")
        #expect(await waitFor(review, file: "b.py"))
        review.review(project.main, commit: Self.shown, file: nil)
        #expect(await eventually { !review.isLoading })
        #expect(project.activeTab?.reviewDiff?.path == "b.py")
        review.select("daemon/session.py")
        #expect(await waitFor(review, file: "daemon/session.py"))
        let tab = try #require(project.activeTab?.reviewDiff)
        review.closeCommit()
        #expect(review.shownCommit == nil)
        #expect(review.comparison == .uncommitted)
        #expect(await eventually { !review.isLoading && review.files.map(\.path) == ["a.py", "b.py"] })
        #expect(review.selectedPath == nil)
        #expect(project.activeTab?.reviewDiff == tab)
        #expect(review.changes(showing: tab)?.selection(of: "daemon/session.py")?.commit == Self.hash)
        review.select("b.py")
        #expect(await waitFor(review, file: "b.py"))
        #expect(review.selection?.commit == nil)
    }

    @Test("A commit stays with its copy: another copy shows its own changes, and coming back shows the commit")
    func commitPerCopy() async throws {
        let setup = try #require(await reviewed())
        let (project, review) = (setup.project, setup.review)
        let workspace = try #require(project.workspaces.first)
        review.review(project.main, commit: Self.shown, file: "daemon/session.py")
        #expect(await waitFor(review, file: "daemon/session.py"))
        review.pick(workspace)
        #expect(await eventually { !review.isLoading && review.target === workspace })
        #expect(review.shownCommit == nil)
        review.pick(project.main)
        #expect(await waitFor(review, file: "daemon/session.py"))
        #expect(review.shownCommit == Self.shown)
    }

    @Test("Another Open in Review replaces the open commit; × goes back to the copy's changes, not to it")
    func replaces() async throws {
        let setup = try #require(await reviewed())
        let (harness, project, review) = (setup.harness, setup.project, setup.review)
        let other = Commit(
            hash: "c5e21aa000",
            parents: ["1", "2"],
            author: "a",
            email: "e",
            date: Date(timeIntervalSince1970: 0),
            subject: "Merged in feature/worktree-fix"
        )
        harness.git.state.withLock { $0.commitDiffs[other.hash] = [modifiedDiff("README.md")] }
        review.review(project.main, commit: Self.shown, file: nil)
        #expect(await eventually { !review.isLoading && review.files.count == 2 && review.shownCommit == Self.shown })
        review.review(project.main, commit: other, file: nil)
        #expect(await eventually { !review.isLoading && review.files.map(\.path) == ["README.md"] })
        #expect(review.shownCommit == other)
        review.closeCommit()
        #expect(await eventually { !review.isLoading && review.files.map(\.path) == ["a.py", "b.py"] })
        #expect(review.shownCommit == nil)
    }

    @Test("Notes on a commit are its own: apart from the copy's, not kept between launches, and named by the commit")
    func notesOnCommit() async throws {
        let setup = try #require(await reviewed())
        let (harness, project, review) = (setup.harness, setup.project, setup.review)
        review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Copy's note")
        review.review(project.main, commit: Self.shown, file: "daemon/session.py")
        #expect(await waitFor(review, file: "daemon/session.py"))
        #expect(review.notebook.notes.isEmpty)
        review.notebook.addNote(
            path: "daemon/session.py",
            line: 2,
            onRemovedLine: false,
            code: "new",
            text: "Replay later."
        )
        #expect(review.notebook.notes.map(\.note.text) == ["Replay later."])
        #expect(review.notebook.notes(of: project.main).map(\.note.text) == ["Copy's note"])
        #expect(review.showsFooter)
        let kept = review.notebook.currentNotes()[PathKey.normalized(project.main.path)]?.notes.map(\.note.text)
        #expect(kept == ["Copy's note"])
        let markdown = try #require(review.notebook.notesMarkdown)
        #expect(
            markdown.hasPrefix(
                "# Review comments on commit a41c9e2 (feat(daemon): ring buffer per session)\n"
                    + "Line numbers are of the files in a41c9e2 (`git show a41c9e2:<path>`); the files may have "
                    + "changed since.\n" + ReviewMarkdown.instruction
                    + "\n\n## daemon/session.py\n- **L2** `new`\n  Replay later."
            )
        )
        // Nothing runs in main: the notes stay, and say why.
        await review.notebook.sendNotes()
        #expect(harness.sent.items.withLock { $0.isEmpty })
        #expect(review.notebook.notes.count == 1)
        review.closeCommit()
        #expect(review.notebook.notes.map(\.note.text) == ["Copy's note"])
        review.review(project.main, commit: Self.shown, file: nil)
        #expect(review.notebook.notes.map(\.note.text) == ["Replay later."])
    }

    @Test("A draft on a commit's file stays with the commit, apart from the copy's drafts")
    func draftsOnCommit() async throws {
        let setup = try #require(await reviewed())
        let (project, review) = (setup.project, setup.review)
        review.review(project.main, commit: Self.shown, file: "daemon/session.py")
        #expect(await waitFor(review, file: "daemon/session.py"))
        let place = NoteDraft.Place(line: 2, onRemovedLine: false, rowText: "new", note: nil, range: nil)
        review.notebook.keepDraft(NoteDraft(place: place, text: "Half a thought"), inFile: "daemon/session.py")
        #expect(review.notebook.draft(inFile: "daemon/session.py")?.text == "Half a thought")
        #expect(review.notebook.currentNotes().isEmpty)
        review.closeCommit()
        #expect(review.notebook.draft(inFile: "daemon/session.py") == nil)
        #expect(review.notebook.drafts.isEmpty)
    }
}
