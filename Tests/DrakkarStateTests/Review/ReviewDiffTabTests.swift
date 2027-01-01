import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Changed files in tabs", .hangGuard)
struct ReviewDiffTabTests {
    private static let hash = "a41c9e2f00"

    private static var repository: ReviewRepository {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py"), modifiedDiff("b.py"), modifiedDiff("c.py")]
        repository.fileText = "one\nnew\n"
        repository.commitDiffs[hash] = [modifiedDiff("a.py")]
        return repository
    }

    private struct Opened {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
        let fix: WorkspaceModel
        let shell: TabModel

        /// The files of diffs in the strip's order, the preview's in brackets.
        var files: [String] {
            project.openTabs.compactMap { tab in
                let path = tab.reviewDiff?.path ?? tab.commitFile.map { "\($0.path)@\($0.shortHash)" }
                return path.map { tab.isPreview ? "[\($0)]" : $0 }
            }
        }

        var row: WorkspaceModel? { project.activeTab.map(project.workspace(of:)) }
    }

    /// `fix` with a shell in front and its changes in the panel.
    private func opened() async throws -> Opened {
        let harness = ReviewHarness(Self.repository)
        let (project, review) = await harness.open()
        let fix = try #require(project.workspaces.first)
        let shell = project.tabState.addTab(in: fix.path, kind: .shell, start: nil)
        review.review(fix)
        #expect(await eventually { !review.isLoading && review.files.count == 3 })
        return Opened(harness: harness, project: project, review: review, fix: fix, shell: shell)
    }

    private func shows(_ path: String, _ review: ReviewStore) async -> Bool {
        await eventually { review.selection?.file.path == path }
    }

    @Test("A diff opened from your branch's row names the folder of its copy once that went outside Drakkar")
    func copyGone() async throws {
        let harness = ReviewHarness(Self.repository)
        let (project, review) = await harness.open()
        review.pick(try #require(project.workspaces.first))
        #expect(await eventually { !review.isLoading && review.files.count == 3 })
        review.select("a.py")
        let diff = try #require(project.activeTab?.reviewDiff)
        #expect(review.goneCopy(of: diff) == nil)

        harness.git.state.withLock { $0.workspaces = [] }
        await project.refreshGit()
        #expect(project.activeTab?.reviewDiff == diff)
        #expect(review.changes(showing: diff) == nil)
        #expect(review.goneCopy(of: diff) == "fix")
    }

    // MARK: - The preview tab

    @Test("A click shows the file in the one preview tab; the next click puts another file in it")
    func clickReplaces() async throws {
        let opened = try await opened()
        let review = opened.review
        review.select("a.py")
        #expect(await shows("a.py", review))
        #expect(opened.files == ["[a.py]"])
        let tab = try #require(opened.project.activeTab)
        #expect(opened.project.tabState.title(of: tab) == "a.py")

        review.select("b.py")
        #expect(await shows("b.py", review))
        #expect(opened.files == ["[b.py]"])
        #expect(opened.project.activeTab === tab)
        #expect(opened.project.tabState.title(of: tab) == "b.py")
    }

    @Test("A double click keeps the file; the next click opens a new preview beside it")
    func doubleClickKeeps() async throws {
        let opened = try await opened()
        let review = opened.review
        review.select("a.py")
        review.select("a.py", keeps: true)
        #expect(opened.files == ["a.py"])
        review.select("b.py")
        #expect(opened.files == ["a.py", "[b.py]"])
        #expect(review.selectedPath == "b.py")

        let preview = try #require(opened.project.activeTab)
        opened.project.tabState.keep(preview)
        review.select("c.py")
        #expect(opened.files == ["a.py", "b.py", "[c.py]"])
    }

    @Test("A click on a file open in a kept tab brings that tab forward and leaves the preview")
    func openTabComesForward() async throws {
        let opened = try await opened()
        let review = opened.review
        review.select("a.py", keeps: true)
        let kept = try #require(opened.project.activeTab)
        review.select("b.py")
        review.select("a.py")
        #expect(opened.project.activeTab === kept)
        #expect(!kept.isPreview)
        #expect(opened.files == ["a.py", "[b.py]"])
    }

    @Test("A commit's file from the Git log and a changed file take turns in the preview tab")
    func sharedWithGitLog() async throws {
        let opened = try await opened()
        let tabs = opened.project.tabState
        opened.review.select("a.py")
        let tab = tabs.openCommitFile(CommitFileTab(hash: Self.hash, path: "a.py", subject: "Add a"))
        #expect(opened.files == ["[a.py@a41c9e2]"])
        #expect(opened.review.selectedPath == nil)
        #expect(opened.review.target === opened.fix)
        #expect(opened.review.shownCommit == nil)
        opened.review.select("b.py")
        #expect(opened.files == ["[b.py]"])
        #expect(opened.project.activeTab === tab)

        tabs.openCommitFile(CommitFileTab(hash: Self.hash, path: "a.py", subject: "Add a"), keeps: true)
        opened.review.select("b.py")
        #expect(opened.files == ["a.py@a41c9e2", "[b.py]"])
    }

    @Test("A file of another copy opens over the row selected now; asked for by its workspace, on that workspace's row")
    func rowStays() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        review.pick(project.main)
        #expect(await eventually { !review.isLoading })
        review.select("a.py")
        #expect(project.activeTab?.reviewDiff?.copy == project.main.path)
        #expect(opened.row === opened.fix)

        project.tabState.newTab(.shell)
        review.review(opened.fix, file: "b.py")
        #expect(opened.row === opened.fix)
        #expect(review.target === opened.fix)
        #expect(project.activeTab?.reviewDiff == ReviewDiffTab(copy: opened.fix.path, path: "b.py"))
        #expect(await shows("b.py", review))
    }

    @Test("A file clicked in the list leaves the keyboard there; one asked for from elsewhere takes it")
    func keyboard() async throws {
        let opened = try await opened()
        let view = opened.project.viewState
        opened.review.select("a.py")
        #expect(view.tabWithoutKeyboard == opened.project.activeTabID)
        opened.review.review(opened.fix, file: "b.py")
        #expect(view.tabWithoutKeyboard == nil)
        opened.review.select("a.py")
        opened.project.tabState.activate(opened.shell)
        #expect(view.tabWithoutKeyboard == nil)
    }

    @Test("The tab of a file names it, whatever its path holds; another kind of tab is no diff")
    func tabContent() {
        let copy = URL(filePath: "/a b/fix/", directoryHint: .isDirectory)
        let commit = ReviewDiffTab.ShownCommit(hash: Self.hash, parent: "p2")
        for diff in [
            ReviewDiffTab(copy: copy, path: "src/\u{1F}od\u{E9}.py"),
            ReviewDiffTab(copy: copy, path: "a.py", commit: commit),
            ReviewDiffTab(copy: copy, path: "a.py", branch: ReviewedBranch(name: "feature/x", project: "api/")),
        ] {
            #expect(ReviewDiffTab(diff.content) == diff)
            #expect(diff.content.title == diff.name)
        }
        #expect(ReviewDiffTab(CommitFileTab(hash: "1", path: "a.py", subject: "").content) == nil)
    }

    // MARK: - What a tab shows

    @Test("The diff of a workspace shows and reads again while the panel and the row are another's")
    func diffOfAnotherWorkspace() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        review.select("a.py", keeps: true)
        #expect(await shows("a.py", review))
        let diff = try #require(project.activeTab?.reviewDiff)
        project.tabState.newTab(.shell)
        #expect(review.target === project.main)
        let changes = try #require(review.changes(showing: diff))
        #expect(changes.copy === opened.fix)
        #expect(changes !== review.changes)

        opened.harness.git.state.withLock { $0.fileText = "one\nnewer\n" }
        review.reload()
        #expect(await eventually { changes.selection(of: "a.py")?.newFileLines == ["one", "newer"] })
    }

    @Test("A reload keeps every open file, also one read when it came; a file no longer changed has nothing to show")
    func reloadKeepsOpenFiles() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        review.select("a.py", keeps: true)
        review.select("b.py", keeps: true)
        #expect(await shows("b.py", review))
        let changes = try #require(review.changes)
        #expect(await eventually { changes.selection(of: "a.py") != nil })
        review.reload()
        #expect(await eventually { !review.isLoading })
        #expect(opened.files == ["a.py", "b.py"])
        #expect(changes.selection(of: "a.py") != nil && changes.selection(of: "b.py") != nil)

        opened.harness.git.state.withLock { $0.diffs.removeAll { $0.change.path == "b.py" } }
        review.reload()
        #expect(await eventually { !review.isLoading })
        #expect(changes.selection(of: "b.py") == nil)
        #expect(!changes.isReading("b.py"))
        #expect(changes.selection(of: "a.py") != nil)
        #expect(project.activeTab?.reviewDiff?.path == "b.py")
    }

    @Test("Git seeing the copy change reads its changes again once, and nothing without a change")
    func reloadWhenChanged() async throws {
        let opened = try await opened()
        let changes = try #require(opened.review.changes)
        let reads = { opened.harness.git.state.withLock { $0.diffTargets.count } }
        let before = reads()
        changes.reloadWhenChanged()
        #expect(!changes.isLoading)
        #expect(reads() == before)
        await opened.project.refreshGit()
        changes.reloadWhenChanged()
        #expect(changes.isLoading)
        #expect(await eventually { !changes.isLoading })
        #expect(reads() == before + 1)
    }

    // MARK: - Notes

    @Test("Notes are the copy's, not the tab's: the same in each of its tabs and whatever the panel shows")
    func notesOfTheCopy() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        review.select("a.py", keeps: true)
        review.select("b.py", keeps: true)
        #expect(await shows("b.py", review))
        let diffs = project.openTabs.compactMap(\.reviewDiff)
        let places = diffs.compactMap { review.changes(showing: $0)?.notesPlace }
        #expect(places.count == 2)

        let notebook = review.notebook
        notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "One", at: places[0])
        notebook.addNote(path: "b.py", line: 2, onRemovedLine: false, code: "new", text: "Two", at: places[1])
        for place in places { #expect(notebook.notes(at: place).map(\.note.text) == ["One", "Two"]) }
        #expect(notebook.notes.count == 2)
        #expect(notebook.notes(inFile: "a.py", at: places[1]).map(\.note.text) == ["One"])

        // The panel on main counts main's notes; a note from the tab still goes to its own copy.
        review.pick(project.main)
        #expect(notebook.notes.isEmpty)
        notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "one", text: "Three", at: places[0])
        #expect(notebook.notes.isEmpty)
        #expect(notebook.notes(of: opened.fix).count == 3)
        review.pick(opened.fix)
        #expect(notebook.notes.count == 3)
        #expect(ReviewMarkdown.render(notebook.notes) == notebook.notesMarkdown)
    }

    @Test("Closing the tab of a file keeps its notes and draft")
    func notesOutliveTab() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        review.select("a.py")
        #expect(await shows("a.py", review))
        let place = try #require(review.changes?.notesPlace)
        review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "new", text: "One")
        let line = NoteDraft.Place(line: 1, onRemovedLine: false, rowText: "one", note: nil, range: nil)
        review.notebook.keepDraft(NoteDraft(place: line, text: "Half"), inFile: "a.py", at: place)
        project.tabState.requestClose(try #require(project.activeTab))
        #expect(opened.files.isEmpty)
        review.select("a.py")
        #expect(await shows("a.py", review))
        #expect(review.notebook.notes(inFile: "a.py", at: place).count == 1)
        #expect(review.notebook.draft(inFile: "a.py", at: place)?.text == "Half")
    }

    // MARK: - Copies that go, the next launch

    @Test("A deleted workspace takes its diffs along; another copy's opened over it goes to your branch's row")
    func deletedWorkspace() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        review.select("a.py", keeps: true)
        review.pick(project.main)
        #expect(await eventually { !review.isLoading })
        review.select("b.py", keeps: true)
        let other = try #require(project.activeTab)
        #expect(other.workspacePath == opened.fix.path)

        project.tabState.closeDiffs(ofCopies: [ReviewStore.key(opened.fix)])
        #expect(opened.files == ["b.py"])
        #expect(other.workspacePath == project.main.path)
    }

    @Test("The tabs of diffs come back in order with the kept ones, the preview, the front and their rows")
    func restored() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        review.select("a.py", keeps: true)
        project.tabState.openCommitFile(CommitFileTab(hash: Self.hash, path: "a.py", subject: "Add a"), keeps: true)
        review.pick(project.main)
        #expect(await eventually { !review.isLoading })
        review.select("b.py")
        project.tabState.activate(try #require(project.openTabs.first { $0.reviewDiff?.path == "a.py" }))
        let state = opened.harness.store.stateKeeper.snapshot()

        let appState = FakeAppState()
        appState.saved.withLock { $0 = state }
        let again = ReviewHarness(Self.repository, root: opened.harness.root, appState: appState)
        let (reopened, reopenedReview) = await again.open()
        let tabs = reopened.openTabs.filter(\.isDiff)
        #expect(tabs.map(\.content) == project.openTabs.filter(\.isDiff).map(\.content))
        #expect(tabs.map(\.isPreview) == [false, false, true])
        #expect(tabs.allSatisfy { $0.workspacePath == opened.fix.path })
        let front = try #require(reopened.activeTab?.reviewDiff)
        #expect(front == ReviewDiffTab(copy: opened.fix.path, path: "a.py"))

        // Nothing read the changes yet: the tab asks for its own.
        #expect(reopenedReview.changes(showing: front) == nil)
        let changes = try #require(reopenedReview.readChanges(for: front))
        #expect(await eventually { changes.selection(of: "a.py")?.newFileLines == ["one", "new"] })
        #expect(reopenedReview.readChanges(for: front) === changes)
    }

    @Test("A saved tab of a copy that is gone has nothing to read; of two saved previews one stays")
    func restoredOddities() async throws {
        let harness = ReviewHarness(Self.repository)
        let (project, review) = await harness.open()
        let gone = URL(filePath: "/gone/", directoryHint: .isDirectory)
        project.restore(
            ProjectLayout(
                root: project.project.root,
                diffs: [
                    DiffTabLayout(.changes(copy: gone, path: "a.py"), openedFrom: gone, isPreview: true),
                    DiffTabLayout(.changes(copy: project.main.path, path: "b.py"), isPreview: true),
                    DiffTabLayout(.changes(copy: project.main.path, path: "b.py")),
                ],
                selectedDiff: 1
            )
        )
        let tabs = project.openTabs.filter(\.isDiff)
        #expect(tabs.map(\.isPreview) == [true, false])
        #expect(tabs.allSatisfy { $0.workspacePath == project.main.path })
        #expect(project.activeTab === tabs.last)
        #expect(review.readChanges(for: try #require(tabs.first?.reviewDiff)) == nil)
    }

    @Test("A file of a commit shown in Review is not saved: the commit does not outlive the project")
    func commitShownIsNotSaved() async throws {
        let opened = try await opened()
        opened.review.review(opened.fix, commit: commit(Self.hash, "Add a"), file: "a.py")
        #expect(opened.project.activeTab?.reviewDiff?.commit?.hash == Self.hash)
        #expect(opened.project.layout().diffs == nil)
        #expect(opened.project.layout().selectedDiff == nil)
    }
}
