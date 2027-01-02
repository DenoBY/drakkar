import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review of a branch the folder is not on")
struct ReviewSwapTests {
    private static let feature = "feature/export-csv"
    private static let tip = "base-\(feature)"

    private struct Opened {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
    }

    private func opened(ahead: Int = 12, own: [FileDiff] = []) async -> Opened {
        var repository = ReviewRepository()
        repository.diffs = own
        repository.ahead = ahead
        repository.commitDiffs[Self.tip] = [modifiedDiff("bookmarks/app.py"), modifiedDiff("bookmarks/store.py")]
        repository.commitFiles["\(Self.tip):bookmarks/app.py"] = "one\nnew\nthree\n"
        repository.commits = [commit("a41c", "Add a")]
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        review.review(against: Self.feature, in: project)
        #expect(await eventually { !review.isLoading && review.targetFacts != nil })
        return Opened(harness: harness, project: project, review: review)
    }

    private func swapped(ahead: Int = 12, own: [FileDiff] = []) async -> Opened {
        let opened = await opened(ahead: ahead, own: own)
        opened.review.swapSides()
        #expect(await eventually { !opened.review.isLoading && opened.review.files.count == 2 })
        return opened
    }

    @Test(
        "With nothing new on main the panel says how far ahead the branch is; with nothing on either side it does not"
    )
    func aheadOfCopy() async {
        let opened = await opened()
        let hint = ReviewAheadOfCopy(
            title: "main has nothing new.",
            detail: "feature/export-csv is 12 commits ahead."
        )
        #expect(opened.review.aheadOfCopy == hint)
        #expect(opened.harness.git.state.withLock { $0.counted }.contains("HEAD..\(Self.feature)"))
        opened.review.compare(.uncommitted)
        #expect(await eventually { !opened.review.isLoading })
        #expect(opened.review.aheadOfCopy == nil)

        #expect(await self.opened(ahead: 0).review.aheadOfCopy == nil)
        #expect(await self.opened(own: [modifiedDiff("a.py")]).review.aheadOfCopy == nil)
    }

    @Test("⇄ shows the branch's files from where it parted, the folder's branch second; ⇄ again goes back")
    func swaps() async {
        let opened = await opened()
        let review = opened.review
        #expect(review.compareLabel?.names == "main ⇄ feature/export-csv")
        #expect(review.compareLabel?.swapHint == "Show the changes of feature/export-csv")

        review.swapSides()
        #expect(await eventually { !review.isLoading && review.files.count == 2 })

        #expect(review.files.map(\.path) == ["bookmarks/app.py", "bookmarks/store.py"])
        #expect(review.targetGroups.additions == 2 && review.targetGroups.deletions == 2)
        let last = opened.harness.git.state.withLock { $0.diffTargets.last }
        #expect(last == .commitAgainst(Self.tip, parent: "base-HEAD"))
        #expect(review.compareLabel?.names == "feature/export-csv ⇄ main")
        #expect(review.compareLabel?.swapHint == "Show the changes of main")
        #expect(review.aheadHint == "12 commits ahead of main")
        #expect(!review.showsWorkspaceListCounts)
        #expect(review.aheadOfCopy == nil)

        review.swapSides()
        #expect(await eventually { !review.isLoading && review.files.isEmpty })
        #expect(review.comparison == .sinceBase)
        #expect(review.compareLabel?.names == "main ⇄ feature/export-csv")
    }

    enum Leaving: CaseIterable {
        case uncommitted, rowReview, anotherCopy, commit, ownFile, anotherBase, branchGone, folderSwitched
    }

    @Test(
        "Another copy, side, commit or base, a deleted branch and a switched folder bring the usual view back",
        arguments: Leaving.allCases
    )
    func leaves(_ leaving: Leaving) async throws {
        let opened = await swapped()
        let (project, review, git) = (opened.project, opened.review, opened.harness.git)
        switch leaving {
        case .uncommitted: review.compare(.uncommitted)
        case .rowReview: review.showOwnChanges()
        case .anotherCopy: review.pick(try #require(project.workspaces.first))
        case .commit: review.review(project.main, commit: commit("a41c", "Add a"), file: nil)
        case .ownFile: review.review(project.main, file: "a.py")
        case .anotherBase: review.review(against: "release", in: project)
        case .branchGone:
            git.state.withLock { _ = $0.missingCommits.insert(Self.feature) }
            review.reload()
        case .folderSwitched:
            git.state.withLock { $0.branches["project"] = "other" }
            review.reload()
        }
        #expect(await eventually { !review.isLoading && review.comparison.branch == nil })
        if leaving == .commit { review.closeCommit() } else { review.pick(project.main) }
        #expect(await eventually { !review.isLoading && review.target === project.main })
        #expect(review.comparison.branch == nil)
        if leaving == .branchGone { #expect(review.compareBase != Self.feature) }
    }

    @Test("The same copy picked again and a write in the folder keep the branch shown")
    func stays() async {
        let opened = await swapped()
        let review = opened.review
        let read = opened.harness.git.state.withLock { $0.diffTargets.count }
        review.pick(opened.project.main)
        #expect(await eventually { !review.isLoading })
        #expect(review.comparison.branch?.name == Self.feature)
        #expect(opened.harness.git.state.withLock { $0.diffTargets.count } == read)
    }

    @Test("A branch picked in the list is the one whose changes show")
    func picksAnother() async {
        let opened = await swapped()
        let review = opened.review
        opened.harness.git.state.withLock {
            $0.commitDiffs["base-release"] = [modifiedDiff("README.md")]
            $0.refs = [BranchRef(name: "release", fullName: "refs/heads/release", kind: .local, target: "2")]
        }
        #expect(await review.baseList()?.current == Self.feature)
        review.pickBase("release")
        #expect(await eventually { !review.isLoading && review.files.map(\.path) == ["README.md"] })
        #expect(review.compareLabel?.names == "release ⇄ main")
    }

    @Test("Nothing in it changes the folder's files: no rollback, git add, Delete, Merge or Push")
    func readOnly() async {
        let opened = await swapped()
        let (review, git) = (opened.review, opened.harness.git)
        review.select("bookmarks/app.py")
        #expect(await eventually { review.selection?.newFileLines == ["one", "new", "three"] })
        #expect(review.selection?.commit == Self.tip)
        #expect(opened.project.fileInFront == nil)
        #expect(opened.project.activeTab?.diffLayout == nil)
        #expect(review.rollbackable(review.files).isEmpty)
        #expect(!review.rollsBackBlocks)
        #expect(review.changes?.showsForDefinition("bookmarks/app.py") == false)
        await review.beginRollback(.all)
        review.beginTrash(.all)
        #expect(review.dialog == nil)
        git.state.withLock {
            $0.commitDiffs[Self.tip] = [FileDiff(change: FileChange(path: "a.py", kind: .untracked), hunks: [])]
        }
        await review.addToGit(.all)
        #expect(git.state.withLock { $0.added }.isEmpty)
        let text = "Read only: the folder is on main"
        #expect(review.finishLine == ReviewFinishLine(mark: .readOnly, text: text, hint: text, main: nil))
    }

    @Test("A workspace's Merge and Push leave the last line while another branch is shown")
    func workspaceLine() async throws {
        let opened = await opened(own: [modifiedDiff("a.py")])
        let review = opened.review
        review.pick(try #require(opened.project.workspaces.first))
        #expect(await eventually { !review.isLoading && review.finishLine?.main == .merge })
        review.swapSides()
        #expect(await eventually { !review.isLoading && review.comparison.branch?.name == "main" })
        #expect(review.finishLine?.text == "Read only: the folder is on worktree-fix")
        #expect(review.finishLine?.main == nil)
    }

    @Test("Notes are the branch's, name it to the agent, and follow their lines when it moves")
    func notes() async throws {
        let opened = await swapped()
        let (review, git) = (opened.review, opened.harness.git)
        review.notebook.addNote(
            path: "bookmarks/app.py",
            line: 2,
            onRemovedLine: false,
            code: "new",
            text: "Quote the commas."
        )
        #expect(review.finishLine?.text == "1 note")
        #expect(review.finishLine?.menu == [[.clearNotes]])
        #expect(review.notebook.notes(of: opened.project.main).isEmpty)
        #expect(review.notebook.currentNotes().isEmpty)
        let markdown = try #require(review.notebook.notesMarkdown)
        #expect(markdown.hasPrefix("# Review comments on branch feature/export-csv\n"))
        #expect(markdown.contains("not in this folder, which is on main"))

        let before = try #require(review.notebook.notes.first)
        let moved = DiffLine(kind: .added, text: "first", oldNumber: nil, newNumber: 1)
        var diff = modifiedDiff("bookmarks/app.py")
        diff.hunks[0].lines =
            [moved] + [
                DiffLine(kind: .context, text: "one", oldNumber: 1, newNumber: 2),
                DiffLine(kind: .removed, text: "old", oldNumber: 2, newNumber: nil),
                DiffLine(kind: .added, text: "new", oldNumber: nil, newNumber: 3),
            ]
        git.state.withLock {
            $0.tips[Self.feature] = "t2"
            $0.commitDiffs["t2"] = [diff]
            $0.commitFiles["t2:bookmarks/app.py"] = "first\none\nnew\nthree\n"
        }
        review.reload()
        #expect(await eventually { !review.isLoading && review.files.count == 1 })
        #expect(review.notebook.notes.map(\.id) == [before.id])
        #expect(review.notebook.notes.first?.note.line == 3)

        review.swapSides()
        #expect(review.notebook.notes.isEmpty)
        review.swapSides()
        #expect(review.notebook.notes.count == 1)
    }

    private func note(_ opened: Opened, on path: String = "bookmarks/app.py") {
        opened.review.notebook.addNote(
            path: path,
            line: 2,
            onRemovedLine: false,
            code: "new",
            text: "Quote the commas."
        )
    }

    enum Ending: CaseIterable {
        case branchGone, folderTookIt
    }

    private func end(_ ending: Ending, _ opened: Opened) {
        opened.harness.git.state.withLock {
            switch ending {
            case .branchGone: $0.missingCommits.insert(Self.feature)
            case .folderTookIt: $0.branches["project"] = Self.feature
            }
        }
        opened.review.reload()
    }

    @Test(
        "A branch that is gone, or taken by the folder, stays as it was read while it has notes, then gives way",
        arguments: Ending.allCases
    )
    func endsWithNotes(_ ending: Ending) async throws {
        let opened = await swapped()
        let review = opened.review
        note(opened)
        end(ending, opened)
        #expect(await eventually { !review.isLoading })
        #expect(review.comparison.branch?.name == Self.feature)
        #expect(review.files.map(\.path) == ["bookmarks/app.py", "bookmarks/store.py"])
        #expect(review.compareLabel?.names == "feature/export-csv ⇄ main")
        #expect(review.finishLine?.text == "1 note" && review.finishLine?.main == .copyNotes)
        let markdown = try #require(review.notebook.notesMarkdown)
        #expect(!markdown.contains("which is on feature/export-csv"))

        if ending == .branchGone {
            review.swapSides()
            #expect(await eventually { !review.isLoading })
            review.swapSides()
            #expect(await eventually { !review.isLoading })
            #expect(review.notebook.notes.count == 1 && review.files.count == 2)
        }

        review.notebook.clearNotes()
        review.changes?.reloadWhenChanged()
        #expect(await eventually { !review.isLoading && review.comparison.branch == nil })
    }

    @Test("A draft alone keeps a branch that is gone; cancelled, it lets it go")
    func endsWithDraft() async {
        let opened = await swapped()
        let review = opened.review
        let place = NoteDraft.Place(line: 2, onRemovedLine: false, rowText: "new", note: nil, range: nil)
        review.notebook.keepDraft(NoteDraft(place: place, text: "Half a thought"), inFile: "bookmarks/app.py")
        end(.branchGone, opened)
        #expect(await eventually { !review.isLoading })
        #expect(review.comparison.branch?.name == Self.feature)
        review.notebook.discardDraft(inFile: "bookmarks/app.py")
        review.changes?.reloadWhenChanged()
        #expect(await eventually { !review.isLoading && review.comparison.branch == nil })
    }

    @Test("A note on a file the branch no longer has is outdated")
    func noteOnGoneFile() async {
        let opened = await swapped()
        let review = opened.review
        review.select("bookmarks/app.py")
        #expect(await eventually { review.selection?.newFileLines != nil })
        note(opened)
        opened.harness.git.state.withLock {
            $0.tips[Self.feature] = "t2"
            $0.commitDiffs["t2"] = [modifiedDiff("bookmarks/store.py")]
            $0.goneAtCommit = ["t2:bookmarks/app.py"]
        }
        review.reload()
        #expect(await eventually { !review.isLoading && review.files.contains { $0.isKeptForNotes } })
        #expect(review.notebook.notes.first?.isOutdated == true)
    }

    @Test("A base that is a commit goes to the agent by its short hash")
    func detachedBase() async throws {
        let hash = "9f3c2ab41d5e6f708192a3b4c5d6e7f801234567"
        let opened = await opened()
        let review = opened.review
        review.pickBase(hash)
        #expect(await eventually { !review.isLoading })
        review.swapSides()
        #expect(await eventually { !review.isLoading && review.comparison.branch?.name == hash })
        note(opened)
        let markdown = try #require(review.notebook.notesMarkdown)
        #expect(markdown.contains("9f3c2ab") && !markdown.contains(hash))
    }

    @Test("Rollback read while the panel moved to the other branch opens no dialog over it")
    func rollbackMovedOn() async {
        let opened = await opened(own: [modifiedDiff("a.py")])
        let (review, held) = (opened.review, opened.harness.git.heldCalls)
        review.compare(.uncommitted)
        #expect(await eventually { !review.isLoading && !review.files.isEmpty })
        held.hold("diff")
        let rollback = Task { await review.beginRollback(.all) }
        #expect(await eventually { held.waiting == 1 })
        review.swapSides()
        held.release()
        await rollback.value
        #expect(review.comparison.branch != nil)
        #expect(review.dialog == nil)
    }
}
