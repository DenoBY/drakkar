import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Review notes kept in memory as the file would keep them, for a second harness to read.
private final class KeptNotes: ReviewNotesStore {
    let projects = Mutex<[String: [String: CopyReviewNotes]]>([:])
    /// Holds ``load(project:)`` back while `load` is held.
    let reads = HeldReads()

    /// Makes every read after it fail, as a host that cannot be reached does.
    let fails = Mutex(false)

    func load(project: String) async -> [String: CopyReviewNotes]? {
        await reads.pass("load")
        guard !fails.withLock({ $0 }) else { return nil }
        return projects.withLock { $0[project] ?? [:] }
    }

    func keep(_ copies: [String: CopyReviewNotes], project: String, previous: [String: CopyReviewNotes]) {
        // As the host does: the change is laid over what is kept.
        let changes = ReviewNotesChanges(from: previous, to: copies)
        projects.withLock { $0[project] = changes.applied(to: $0[project] ?? [:]) }
    }

    func forget(project: String) {
        projects.withLock { $0[project] = nil }
    }

    func flush() async {}

    /// What is kept for every copy of every project.
    var copies: [String: CopyReviewNotes] {
        projects.withLock { $0.values.reduce(into: [:]) { $0.merge($1) { first, _ in first } } }
    }
}

@MainActor
@Suite("Review notes kept between launches and on their code", .hangGuard)
struct ReviewSavedNotesTests {
    private static var repository: ReviewRepository {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py"), modifiedDiff("b.py")]
        repository.fileText = "one\nnew\n"
        return repository
    }

    /// A project on the fakes with `fix` open in Review.
    private struct Opened {
        let project: ProjectStore
        let review: ReviewStore
        let fix: WorkspaceModel
    }

    private func opened(_ harness: ReviewHarness) async throws -> Opened {
        let (project, review) = await harness.open()
        let fix = try #require(project.workspaces.first { $0.folderName == "fix" })
        review.review(fix)
        #expect(await eventually { !review.isLoading && review.selection != nil })
        return Opened(project: project, review: review, fix: fix)
    }

    private func setFile(_ text: String, in harness: ReviewHarness) {
        harness.git.state.withLock { $0.fileText = text }
    }

    @Test("Notes and drafts written in one launch come back in the next")
    func comeBack() async throws {
        let kept = KeptNotes()
        let harness = ReviewHarness(Self.repository, notes: kept)
        let first = try await opened(harness)
        let note = try #require(
            first.review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Why new?")
        )
        let place = NoteDraft.Place(line: 1, onRemovedLine: false, rowText: "one")
        first.review.notebook.keepDraft(NoteDraft(place: place, text: "Half written"), inFile: "b.py")
        #expect(kept.copies[ReviewStore.key(first.fix)]?.notes == [note])

        let again = ReviewHarness(Self.repository, root: harness.root, notes: kept)
        let second = try await opened(again)
        #expect(second.review.notebook.notes(of: second.fix).map(\.id) == [note.id])
        #expect(second.review.notebook.notes.first?.note.text == "Why new?")
        #expect(second.review.notebook.draft(inFile: "b.py") == NoteDraft(place: place, text: "Half written"))
        withExtendedLifetime((harness, again)) {}
    }

    @Test("Notes and drafts read again while the host cannot be read stay as they are")
    func failedReloadKeepsNotesAndDrafts() async throws {
        let kept = KeptNotes()
        let harness = ReviewHarness(Self.repository, notes: kept)
        let opened = try await opened(harness)
        let note = try #require(
            opened.review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Why new?")
        )
        let place = NoteDraft.Place(line: 1, onRemovedLine: false, rowText: "one")
        opened.review.notebook.keepDraft(NoteDraft(place: place, text: "Half written"), inFile: "b.py")
        kept.fails.withLock { $0 = true }
        await opened.review.notebook.reloadNotes()
        #expect(opened.review.notebook.notes(of: opened.fix).map(\.id) == [note.id])
        #expect(opened.review.notebook.draft(inFile: "b.py") == NoteDraft(place: place, text: "Half written"))
        withExtendedLifetime(harness) {}
    }

    @Test("A note held for the server while the notes are read again stays after the read")
    func heldDuringReload() async throws {
        let kept = KeptNotes()
        let harness = ReviewHarness(Self.repository, notes: kept)
        let opened = try await opened(harness)
        kept.reads.hold("load")
        let reload = Task { await opened.review.notebook.reloadNotes() }
        #expect(await eventually { kept.reads.waiting == 1 })

        // The server stopped answering mid-read: the note waits on this Mac.
        opened.review.notebook.holdNotes()
        let note = try #require(
            opened.review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Why new?")
        )
        kept.reads.release()
        await reload.value

        #expect(opened.review.notebook.notes(of: opened.fix).map(\.id) == [note.id])
        withExtendedLifetime(harness) {}
    }

    @Test("Notes kept from the last launch are checked against the files on the first load")
    func checkedOnFirstLoad() async throws {
        let kept = KeptNotes()
        let harness = ReviewHarness(Self.repository, notes: kept)
        let first = try await opened(harness)
        first.review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Why new?")

        var moved = Self.repository
        moved.fileText = "zero\none\nnew\n"
        let again = ReviewHarness(moved, root: harness.root, notes: kept)
        let second = try await opened(again)
        #expect(await eventually { second.review.notebook.notes.first?.note.line == 3 })
        #expect(second.review.notebook.notes.first?.rowLine == 3)
        #expect(second.review.notebook.notes.first?.isOutdated == false)
        withExtendedLifetime((harness, again)) {}
    }

    @Test("A write above a note moves it with its code; code gone marks it outdated, code back makes it current")
    func followsItsCode() async throws {
        let kept = KeptNotes()
        let harness = ReviewHarness(Self.repository, notes: kept)
        let setup = try await opened(harness)
        let (review, fix) = (setup.review, setup.fix)
        review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Why new?")

        setFile("zero\none\nnew\n", in: harness)
        review.reload()
        #expect(await eventually { review.notebook.notes.first?.note.line == 3 })
        #expect(review.notebook.notes.first?.rowLine == 3)
        #expect(kept.copies[ReviewStore.key(fix)]?.notes.first?.note.line == 3)

        setFile("zero\none\n", in: harness)
        review.reload()
        #expect(await eventually { review.notebook.notes.first?.isOutdated == true })
        #expect(review.notebook.notes.first?.note.line == 3)
        #expect(review.notebook.notes.count == 1)
        // Sent as it was written: its line and code.
        #expect(review.notebook.notesMarkdown?.contains("new") == true)

        setFile("new\n", in: harness)
        review.reload()
        #expect(await eventually { review.notebook.notes.first?.isOutdated == false })
        #expect(review.notebook.notes.first?.note.line == 1)
        withExtendedLifetime(harness) {}
    }

    @Test("A file whose change was reverted stays listed while it has notes, for its notes only")
    func revertedFileKeptForNotes() async throws {
        let harness = ReviewHarness(Self.repository)
        let review = try await opened(harness).review
        review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Why new?")
        harness.git.state.withLock { $0.diffs = [modifiedDiff("b.py")] }
        review.reload()
        #expect(await eventually { review.files.first { $0.path == "a.py" }?.isKeptForNotes == true })
        #expect(review.changedFiles.map(\.path) == ["b.py"])
        #expect(review.files(in: .all).map(\.path) == ["b.py"])
        #expect(!review.rollbackable(review.files).contains { $0.path == "a.py" })
        #expect(review.notebook.notes.first?.isOutdated == false)
        review.notebook.clearNotes()
        review.reload()
        #expect(await eventually { !review.isLoading && review.files.map(\.path) == ["b.py"] })
        withExtendedLifetime(harness) {}
    }

    @Test("A file kept for its notes that is gone from disk stays listed and its notes are outdated")
    func goneFileKeptForNotes() async throws {
        let harness = ReviewHarness(Self.repository)
        let review = try await opened(harness).review
        review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Why new?")
        review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "", text: "And the top")
        harness.git.state.withLock { state in
            state.diffs = [modifiedDiff("b.py")]
            state.missingFiles = ["a.py"]
        }
        review.reload()
        #expect(await eventually { review.notebook.notes.count(where: \.isOutdated) == 2 })
        #expect(review.files.first { $0.path == "a.py" }?.isKeptForNotes == true)
        withExtendedLifetime(harness) {}
    }

    @Test("Editing an outdated note keeps it outdated; the target counts its outdated notes")
    func editOutdated() async throws {
        let harness = ReviewHarness(Self.repository)
        let review = try await opened(harness).review
        let note = try #require(
            review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Why new?")
        )
        review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "one", text: "Fine")
        setFile("one\nnewer\n", in: harness)
        review.reload()
        #expect(await eventually { review.notebook.notes.count(where: \.isOutdated) == 1 })
        review.notebook.updateNote(note.id, text: "Why newer?")
        #expect(review.notebook.notes.first { $0.id == note.id }?.isOutdated == true)
        #expect(review.notebook.notes.first { $0.id == note.id }?.note.text == "Why newer?")
        #expect(review.notebook.notesMarkdown?.contains("- **L2 (line changed; the note was on)** `new`") == true)
        withExtendedLifetime(harness) {}
    }

    @Test("Deleting a copy drops its kept notes; sending or clearing them does too")
    func goWithTheCopy() async throws {
        let kept = KeptNotes()
        let harness = ReviewHarness(Self.repository, notes: kept)
        let setup = try await opened(harness)
        let (project, review, fix) = (setup.project, setup.review, setup.fix)
        review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Why new?")
        review.notebook.keepDraft(
            NoteDraft(place: NoteDraft.Place(line: 1, onRemovedLine: false, rowText: "one"), text: "Half"),
            inFile: "b.py"
        )
        review.pick(project.main)
        #expect(await eventually { !review.isLoading })
        review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "On main")
        #expect(kept.copies.count == 2)

        review.forget(copyAt: fix.path)
        #expect(kept.copies[ReviewStore.key(fix)] == nil)
        #expect(kept.copies[ReviewStore.key(project.main)]?.notes.count == 1)

        review.notebook.clearNotes()
        #expect(kept.copies.isEmpty)
        withExtendedLifetime(harness) {}
    }

    @Test("A copy forgotten while the kept notes are read does not get them back")
    func forgottenWhileRead() async throws {
        let kept = KeptNotes()
        let harness = ReviewHarness(Self.repository, notes: kept)
        let fixPath = PathKey.normalized(harness.root.appending(path: ".worktrees/fix"))
        let note = LineNote(note: ReviewNote(path: "a.py", line: 2, code: "new", text: "Kept"), onRemovedLine: false)
        kept.keep([fixPath: CopyReviewNotes(notes: [note])], project: PathKey.normalized(harness.root), previous: [:])
        kept.reads.hold("load")
        let (project, review) = await harness.open()
        let fix = try #require(project.workspaces.first { $0.folderName == "fix" })
        #expect(ReviewStore.key(fix) == fixPath)
        review.forget(copyAt: fix.path)
        kept.reads.release()
        await review.notebook.notesReady()
        #expect(review.notebook.notes(of: fix).isEmpty)
        #expect(kept.copies.isEmpty)
        withExtendedLifetime(harness) {}
    }

    @Test("A workspace made at the path of an earlier one does not get its saved notes, Review not opened yet")
    func earlierWorkspaceForgottenWithoutReview() async throws {
        let kept = KeptNotes()
        let harness = ReviewHarness(Self.repository, notes: kept)
        let fixURL = harness.root.appending(path: ".worktrees/fix", directoryHint: .isDirectory)
        let note = LineNote(note: ReviewNote(path: "a.py", line: 2, code: "new", text: "Old"), onRemovedLine: false)
        kept.keep(
            [PathKey.normalized(fixURL): CopyReviewNotes(notes: [note])],
            project: PathKey.normalized(harness.root),
            previous: [:]
        )
        await harness.store.start(launchDirectory: nil)
        let project = await harness.store.opened(harness.root)
        project.worktrees.forgetEarlierWorkspace(at: fixURL)
        let review = harness.center.store(for: project)
        await review.notebook.notesReady()
        #expect(kept.copies.isEmpty)
        let fix = try #require(project.workspaces.first { $0.folderName == "fix" })
        #expect(review.notebook.notes(of: fix).isEmpty)
    }

    @Test("A project removed from Welcome keeps its saved notes, open or not: Open folder brings them back")
    func removedProjectKeepsNotes() async throws {
        let kept = KeptNotes()
        let harness = ReviewHarness(Self.repository, notes: kept)
        let root = PathKey.normalized(harness.root)
        let note = LineNote(note: ReviewNote(path: "a.py", line: 2, code: "new", text: "Old"), onRemovedLine: false)
        let copies = [root: CopyReviewNotes(notes: [note])]
        kept.keep(copies, project: root, previous: [:])
        await harness.store.start(launchDirectory: nil)
        _ = await harness.store.opened(harness.root)
        harness.store.knownProjects.removeKnownProject(harness.root)
        #expect(harness.store.appWindows.project(at: harness.root) == nil)
        #expect(kept.projects.withLock { $0[root] } == copies)
    }

    @Test("A file listed only for its notes and too large to read says so, as a new file does")
    func keptFileTooLarge() async throws {
        let harness = ReviewHarness(Self.repository)
        let review = try await opened(harness).review
        review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "Why new?")
        harness.git.state.withLock { state in
            state.diffs = [modifiedDiff("b.py")]
            state.fileSizes["a.py"] = 3_000_000
        }
        review.reload()
        #expect(
            await eventually { review.files.first { $0.path == "a.py" }?.unreadable == .tooLarge(bytes: 3_000_000) }
        )
        #expect(review.notebook.notes.first?.isOutdated == false)
        withExtendedLifetime(harness) {}
    }
}
