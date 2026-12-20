import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("Review file actions")
struct ReviewFileActionsTests {
    private let files = [
        ReviewFile(path: "daemon/conn.py", kind: .modified, additions: 31, deletions: 9),
        ReviewFile(path: "daemon/session.py", kind: .added, additions: 84, deletions: 0),
        ReviewFile(path: "daemon/scratch.py", kind: .untracked, additions: 1, deletions: 0),
        ReviewFile(path: "daemon.py", kind: .modified, additions: 1, deletions: 1),
        ReviewFile(
            path: "tests/test_conn.py",
            oldPath: "tests/test_daemon.py",
            kind: .renamed,
            additions: 0,
            deletions: 0
        ),
    ]

    @Test("A folder covers the files inside it and not a file named like it; its untracked ones are the group's")
    func folderScope() {
        let paths = ReviewScope.folder("daemon").files(in: files).map(\.path)
        #expect(paths == ["daemon/conn.py", "daemon/session.py"])
        #expect(ReviewScope.unversionedFolder("daemon").files(in: files).map(\.path) == ["daemon/scratch.py"])
        #expect(ReviewScope.file("daemon.py").files(in: files).map(\.path) == ["daemon.py"])
        #expect(ReviewScope.all.files(in: files).count == files.count)
    }

    @Test("Rollback leaves untracked files out, Add to git takes only them")
    func untrackedSplit() {
        let folder = ReviewScope.folder("daemon").files(in: files)
        #expect(ReviewFileActions.rollbackable(folder).map(\.path) == ["daemon/conn.py", "daemon/session.py"])
        #expect(ReviewFileActions.untracked(ReviewScope.all.files(in: files)).map(\.path) == ["daemon/scratch.py"])
    }

    @Test("A renamed file rolls back both its paths")
    func renamePaths() {
        let renamed = ReviewScope.folder("tests").files(in: files)
        #expect(ReviewFileActions.gitPaths(renamed) == ["tests/test_conn.py", "tests/test_daemon.py"])
        #expect(ReviewFileActions.isAdded(renamed[0]))
    }

    @Test("A copied file rolls back only itself, not the file it was copied from")
    func copyPaths() {
        let copied = ReviewFile(path: "b.py", oldPath: "a.py", kind: .copied, additions: 0, deletions: 0)
        #expect(ReviewFileActions.gitPaths([copied]) == ["b.py"])
    }

    @Test("The summary counts checked files by kind of change")
    func summary() {
        #expect(ReviewFileActions.summary([]) == "Nothing checked")
        #expect(ReviewFileActions.summary(Array(files.prefix(2)) + [files[3]]) == "1 added · 2 modified")
        #expect(ReviewFileActions.summary([files[4]]) == "1 renamed")
    }
}

@MainActor
@Suite("Review rollback")
struct ReviewRollbackTests {
    /// The fakes with `copy` open in Review; keep it while the test runs, the stores hold the project weakly.
    private struct Reviewed {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
    }

    /// `uncommitted` are the tracked files git status lists; "vs" rolls back only those.
    private func reviewed(_ copy: String, uncommitted: [FileChange] = []) async -> Reviewed? {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("daemon/conn.py"), addedDiff("daemon/session.py"), modifiedDiff("README.md")]
        repository.untracked = ["daemon/scratch.py"]
        repository.uncommitted = uncommitted
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let found = copy == "main" ? project.main : project.workspaces.first { $0.folderName == copy }
        guard let workspace = found else { return nil }
        review.review(workspace)
        _ = await eventually { !review.isLoading && review.selection != nil }
        return Reviewed(harness: harness, project: project, review: review)
    }

    private func rollbackFacts(_ review: ReviewStore) -> RollbackFacts? {
        guard case .rollback(let facts) = review.dialog else { return nil }
        return facts
    }

    @Test("Rollback on a folder checks its tracked files and lists every other tracked change")
    func folder() async throws {
        let setup = try #require(await reviewed("main"))
        await setup.review.beginRollback(.folder("daemon"))
        let facts = try #require(rollbackFacts(setup.review))
        #expect(facts.files.map(\.path) == ["daemon/conn.py", "daemon/session.py", "README.md"])
        #expect(facts.checked == ["daemon/conn.py", "daemon/session.py"])
        #expect(facts.revision == "HEAD")
        #expect(facts.head == "head-pr".replacingOccurrences(of: "pr", with: "project").prefix(7).description)
    }

    @Test("Rollback all checks every tracked change; an untracked file opens nothing")
    func all() async throws {
        let setup = try #require(await reviewed("main"))
        await setup.review.beginRollback(.file("daemon/scratch.py"))
        #expect(setup.review.dialog == nil)
        await setup.review.beginRollback(.all)
        let facts = try #require(rollbackFacts(setup.review))
        #expect(facts.checked == ["daemon/conn.py", "daemon/session.py", "README.md"])
    }

    @Test("Rollback runs git on the checked files and remembers Delete local copies")
    func run() async throws {
        let setup = try #require(await reviewed("main"))
        await setup.review.beginRollback(.all)
        await setup.review.runRollback(["daemon/session.py"], deletingAdded: true)
        let rollbacks = setup.harness.git.state.withLock { $0.rollbacks }
        #expect(rollbacks.map(\.paths) == [["daemon/session.py"]])
        #expect(rollbacks.first?.revision == "HEAD")
        #expect(rollbacks.first?.deletingAdded == true)
        #expect(rollbacks.first?.folder == setup.project.main.path)
        #expect(setup.review.dialog == nil)
        #expect(setup.review.deletesAddedCopies)
    }

    @Test("A checked file written again after the dialog opened is not rolled back, and the notice says so")
    func changedSinceShown() async throws {
        let setup = try #require(await reviewed("main"))
        await setup.review.beginRollback(.all)
        setup.harness.git.state.withLock { state in
            state.diffs[0].hunks[0].lines.append(DiffLine(kind: .added, text: "more", oldNumber: nil, newNumber: 3))
        }
        await setup.review.runRollback(["daemon/conn.py", "README.md"], deletingAdded: false)
        #expect(setup.harness.git.state.withLock { $0.rollbacks }.isEmpty)
        guard case .failure(let title, let detail)? = setup.review.notice else {
            Issue.record("expected a notice")
            return
        }
        #expect(title == "Nothing rolled back")
        #expect(detail.hasPrefix("conn.py changed"))
    }

    @Test("A file git pairs into a rename with an unchecked one is not taken for changed since the dialog opened")
    func renamePairedWithUnchecked() async throws {
        let deleted = FileDiff(change: FileChange(path: "old.py", kind: .deleted), hunks: [])
        let added = addedDiff("new.py")
        var repository = ReviewRepository()
        repository.diffs = [deleted, added]
        repository.diffOfPaths = { paths in
            guard Set(paths).isSuperset(of: ["old.py", "new.py"]) else {
                return paths.isEmpty ? [deleted, added] : [deleted, added].filter { paths.contains($0.change.path) }
            }
            return [FileDiff(change: FileChange(path: "new.py", oldPath: "old.py", kind: .renamed), hunks: added.hunks)]
        }
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        review.review(project.main)
        _ = await eventually { !review.isLoading && review.selection != nil }
        await review.beginRollback(.all)
        try #require(rollbackFacts(review)?.files.map(\.path).sorted() == ["new.py", "old.py"])
        await review.runRollback(["old.py"], deletingAdded: false)
        #expect(review.notice == nil)
        #expect(harness.git.state.withLock { $0.rollbacks }.map(\.paths) == [["old.py"]])
    }

    @Test("Against the base, Rollback lists and discards only uncommitted changes, back to HEAD")
    func workspace() async throws {
        let session = FileChange(path: "daemon/session.py", kind: .modified)
        let setup = try #require(await reviewed("fix", uncommitted: [session]))
        #expect(setup.review.comparison == .sinceBase)
        await setup.review.beginRollback(.file("README.md"))
        #expect(rollbackFacts(setup.review) == nil)
        await setup.review.beginRollback(.all)
        let facts = try #require(rollbackFacts(setup.review))
        #expect(facts.revision == "HEAD")
        // Added in a commit, only modified since: it goes back to HEAD as a modified file.
        #expect(facts.files.map(\.path) == ["daemon/session.py"])
        #expect(facts.files.first?.kind == .modified)
        await setup.review.runRollback(["daemon/session.py"], deletingAdded: false)
        let rollbacks = setup.harness.git.state.withLock { $0.rollbacks }
        #expect(rollbacks.first?.revision == "HEAD")
        #expect(rollbacks.first?.folder == setup.project.workspaces.first?.path)
    }

    @Test("Rollback from the Files tree reads the copy's own changes, whatever Review shows, and checks the row's")
    func fromFiles() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("daemon/conn.py"), addedDiff("daemon/session.py"), modifiedDiff("README.md")]
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let workspace = try #require(project.workspaces.first { $0.folderName == "fix" })
        #expect(review.target == nil)

        await review.beginRollback(.folder("daemon"), in: workspace)
        let facts = try #require(rollbackFacts(review))
        #expect(facts.workspace === workspace)
        #expect(facts.files.map(\.path) == ["daemon/conn.py", "daemon/session.py", "README.md"])
        #expect(facts.checked == ["daemon/conn.py", "daemon/session.py"])
        #expect(facts.revision == "HEAD" && facts.head == String("head-fix".prefix(7)))
        review.closeDialog()

        await review.beginRollback(.file("README.md"), in: project.main)
        #expect(rollbackFacts(review)?.checked == ["README.md"])
        await review.runRollback(["README.md"], deletingAdded: false)
        let rollbacks = harness.git.state.withLock { $0.rollbacks }
        #expect(rollbacks.map(\.paths) == [["README.md"]])
        #expect(rollbacks.first?.folder == project.main.path)

        // A file with nothing uncommitted opens nothing.
        await review.beginRollback(.file("notes.txt"), in: project.main)
        #expect(review.dialog == nil)
    }

    @Test("A workspace in Uncommitted rolls its files back to HEAD")
    func workspaceUncommitted() async throws {
        let setup = try #require(await reviewed("fix"))
        setup.review.compare(.uncommitted)
        _ = await eventually { !setup.review.isLoading && setup.review.selection != nil }
        await setup.review.beginRollback(.file("README.md"))
        let facts = try #require(rollbackFacts(setup.review))
        #expect(facts.revision == "HEAD")
        #expect(facts.checked == ["README.md"])
    }

    @Test("Add to git adds only the untracked files of the scope: a tracked folder has none")
    func addToGit() async throws {
        let setup = try #require(await reviewed("main"))
        await setup.review.addToGit(.folder("daemon"))
        #expect(setup.harness.git.state.withLock { $0.added }.isEmpty)
        await setup.review.addToGit(.unversionedFolder("daemon"))
        #expect(setup.harness.git.state.withLock { $0.added } == ["daemon/scratch.py"])
    }

    @Test("Delete moves the files of a folder row to the Trash after the confirmation; the group's are its own")
    func trash() async throws {
        let setup = try #require(await reviewed("main"))
        setup.review.beginTrash(.folder("daemon"))
        guard case .trash(let facts) = setup.review.dialog else {
            Issue.record("expected the delete confirmation")
            return
        }
        #expect(facts.folder == "daemon")
        #expect(facts.files.count == 2)
        await setup.review.runTrash()
        let trashed = setup.harness.git.state.withLock { $0.trashed }
        #expect(trashed.map(\.lastPathComponent) == ["conn.py", "session.py"])
        setup.review.beginTrash(.unversioned)
        guard case .trash(let group) = setup.review.dialog else {
            Issue.record("expected the delete confirmation of the group")
            return
        }
        #expect(group.folder == nil)
        #expect(group.files.allSatisfy { $0.kind == .untracked })
        #expect(trashed.allSatisfy { $0.path().hasPrefix(setup.project.main.path.path()) })
    }

    @Test("Your branch shows the footer only with notes; a workspace with changes always")
    func footer() async throws {
        let setup = try #require(await reviewed("main"))
        #expect(!setup.review.showsFooter)
        setup.review.notebook.addNote(path: "README.md", line: 2, onRemovedLine: false, code: "new", text: "why?")
        #expect(setup.review.showsFooter)
        let workspace = try #require(setup.project.workspaces.first)
        setup.review.pick(workspace)
        _ = await eventually { !setup.review.isLoading && setup.review.selection != nil }
        #expect(setup.review.showsFooter)
    }
}

/// A new file in the index with two lines.
func addedDiff(_ path: String) -> FileDiff {
    let lines = [
        DiffLine(kind: .added, text: "one", oldNumber: nil, newNumber: 1),
        DiffLine(kind: .added, text: "two", oldNumber: nil, newNumber: 2),
    ]
    let hunk = Hunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 2, header: "", lines: lines)
    return FileDiff(change: FileChange(path: path, kind: .added), hunks: [hunk])
}
