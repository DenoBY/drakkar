import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The one line under the changes in the Changes panel; that of a workspace of several repositories is in
/// ``GroupFinishTests``.
@MainActor
@Suite("The last line of the Changes panel", .hangGuard)
struct ReviewFinishLineTests {
    private struct Shown {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
        let copy: WorkspaceModel
    }

    private enum Copy {
        case main
        case workspace
        case agents
    }

    /// The fakes with the changes of `copy` in the panel: `a.py` and `b.py`, unless `change` says otherwise.
    private func shown(_ copy: Copy, _ change: (inout ReviewRepository) -> Void = { _ in }) async throws -> Shown {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py"), modifiedDiff("b.py")]
        repository.fileText = "one\nnew\n"
        repository.agentCopies = ["agent-a1"]
        change(&repository)
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let found =
            switch copy {
            case .main: project.main
            case .workspace: try #require(project.workspaces.first)
            case .agents: try #require(project.agentWorktrees(of: project.main).first)
            }
        review.review(found)
        #expect(await eventually { !review.isLoading })
        return Shown(harness: harness, project: project, review: review, copy: found)
    }

    private func note(_ review: ReviewStore, _ path: String = "a.py", line: Int = 2) {
        review.notebook.addNote(
            path: path,
            line: line,
            onRemovedLine: false,
            code: line == 1 ? "one" : "new",
            text: "Why?"
        )
    }

    private func startAgent(_ shown: Shown) async throws {
        let tabs = shown.project.tabState
        if shown.copy.isMain { tabs.newTab(.claude) } else { tabs.open(shown.copy) }
        let pane = try #require(shown.project.activeTab?.agentPane)
        #expect(await eventually { pane.command != nil })
    }

    private static let noNotes = "No notes yet · click a line number or press ↵"

    @Test("Your branch has no line without notes; with them it sends, or copies while no agent runs")
    func ownBranch() async throws {
        let shown = try await shown(.main)
        let review = shown.review
        #expect(review.finishLine == nil)
        note(review)
        #expect(
            review.finishLine
                == ReviewFinishLine(
                    mark: .notes,
                    text: "1 note",
                    hint: "1 note in 1 file",
                    main: .copyNotes,
                    menu: [[.clearNotes]]
                )
        )
        try await startAgent(shown)
        #expect(review.finishLine?.main == .sendNotes)
        #expect(review.finishLine?.menu == [[.copyNotes, .clearNotes]])
    }

    @Test("A workspace without notes merges, Push and Delete in the menu; it says nothing beside the button")
    func workspaceWithoutNotes() async throws {
        let shown = try await shown(.workspace)
        #expect(
            shown.review.finishLine
                == ReviewFinishLine(
                    mark: .notes,
                    hint: Self.noNotes,
                    main: .merge,
                    menu: [[.push], [.delete]]
                )
        )
    }

    @Test("A workspace with notes sends them to its agent, or copies them; Merge goes to the menu")
    func workspaceWithNotes() async throws {
        let shown = try await shown(.workspace)
        let review = shown.review
        note(review)
        note(review, "b.py")
        note(review, "b.py", line: 1)
        let copies = ReviewFinishLine(
            mark: .notes,
            text: "3 notes",
            hint: "3 notes in 2 files",
            main: .copyNotes,
            menu: [[.clearNotes], [.merge, .push], [.delete]]
        )
        #expect(review.finishLine == copies)
        try await startAgent(shown)
        var sends = copies
        sends.main = .sendNotes
        sends.menu = [[.copyNotes, .clearNotes], [.merge, .push], [.delete]]
        #expect(review.finishLine == sends)
    }

    @Test("The tooltip counts the notes on changed lines and the drafts, which do not go with them")
    func hintCounts() async throws {
        let shown = try await shown(.workspace)
        let review = shown.review
        let place = NoteDraft.Place(line: 1, onRemovedLine: false, rowText: "one", note: nil, range: nil)
        review.notebook.keepDraft(NoteDraft(place: place, text: "Half"), inFile: "b.py")
        #expect(review.finishLine?.hint == Self.noNotes + " · 1 draft")
        note(review)
        note(review, "b.py")
        shown.harness.git.state.withLock { $0.fileText = "one\nnewer\n" }
        review.reload()
        #expect(await eventually { review.notebook.notes.count(where: \.isOutdated) == 2 })
        #expect(review.finishLine?.text == "2 notes")
        #expect(review.finishLine?.hint == "2 notes in 2 files · 2 on changed lines · 1 draft")
    }

    @Test("A workspace without changes, commits or notes has no line")
    func cleanWorkspace() async throws {
        let shown = try await shown(.workspace) { $0.diffs = [] }
        #expect(shown.review.files.isEmpty)
        #expect(shown.review.finishLine == nil)
    }

    @Test("Review names an agent's copy as its row does: by its folder, then by the branch its agent moved it onto")
    func copyName() async throws {
        let shown = try await shown(.agents)
        #expect(shown.review.name(of: shown.copy) == "agent-a1")
        #expect(shown.project.shortName(of: shown.copy) == "a1")
        shown.copy.branch = "feature/io"
        #expect(shown.review.name(of: shown.copy) == "feature/io")
        #expect(shown.project.shortName(of: shown.copy) == "feature/io")
    }

    @Test("An agent's copy opens a terminal with Delete beside; with notes both go to the menu")
    func agentsCopy() async throws {
        let shown = try await shown(.agents)
        let review = shown.review
        #expect(
            review.finishLine
                == ReviewFinishLine(
                    mark: .notes,
                    hint: Self.noNotes,
                    main: .openTerminal,
                    beside: .delete
                )
        )
        note(review)
        #expect(
            review.finishLine
                == ReviewFinishLine(
                    mark: .notes,
                    text: "1 note",
                    hint: "1 note in 1 file",
                    main: .copyNotes,
                    menu: [[.clearNotes], [.openTerminal], [.delete]]
                )
        )
    }

    @Test("A merge stopped in the workspace is resolved or aborted; its notes are counted beside, with their actions")
    func stoppedMerge() async throws {
        let shown = try await shown(.workspace) {
            $0.operations = ["fix": ResolveConflictsTests.mergeStop(["a.py", "b.py"])]
        }
        let review = shown.review
        var line = ReviewFinishLine(
            mark: .stopped,
            text: "Merging · 2 conflicts",
            hint: "Merge of main in progress · 2 files with conflicts",
            main: .resolveStop,
            menu: [[.abortStop], [.delete]]
        )
        #expect(review.finishLine == line)
        note(review)
        line.notes = 1
        line.hint = "Merge of main in progress · 2 files with conflicts · 1 note"
        line.menu = [[.abortStop], [.copyNotes, .clearNotes], [.delete]]
        #expect(review.finishLine == line)
        try await startAgent(shown)
        line.menu = [[.abortStop], [.sendNotes, .copyNotes, .clearNotes], [.delete]]
        #expect(review.finishLine == line)
    }

    @Test("A stopped rebase says where it is, in a workspace that shows no change too")
    func stoppedRebase() async throws {
        let shown = try await shown(.workspace) {
            $0.diffs = []
            $0.operations = ["fix": ResolveConflictsTests.rebaseStop(2, of: 5, ["a.py"])]
        }
        let line = try #require(shown.review.finishLine)
        #expect(line.mark == .stopped)
        #expect(line.text == "Rebasing · 1 conflict")
        #expect(line.hint == "Rebase onto main stopped at commit 2 of 5 · 1 file with conflicts")
        #expect(line.main == .resolveStop)
    }

    @Test("A merge stopped in your main checkout is not the panel's to resolve")
    func stoppedInMain() async throws {
        let shown = try await shown(.main) {
            $0.operations = ["project": ResolveConflictsTests.mergeStop(["a.py"])]
        }
        #expect(shown.review.finishLine == nil)
        note(shown.review)
        #expect(shown.review.finishLine?.mark == .notes)
    }

    @Test("A merged workspace has only Delete left, its notes no longer in the way")
    func merged() async throws {
        let shown = try await shown(.workspace)
        shown.copy.markMerged(tip: "head-fix")
        let summary = "merged into main · nothing left to merge"
        let line = ReviewFinishLine(mark: .merged, text: summary, hint: summary, main: .delete)
        #expect(shown.review.finishLine == line)
        note(shown.review)
        #expect(shown.review.finishLine == line)
    }

    @Test("A commit has a line only for its notes, whatever its copy could do")
    func commitShown() async throws {
        let shown = try await shown(.workspace) {
            $0.commitDiffs["a41c"] = [modifiedDiff("c.py")]
            $0.operations = ["fix": ResolveConflictsTests.mergeStop(["a.py"])]
        }
        let review = shown.review
        note(review)
        review.review(shown.copy, commit: commit("a41c", "Add c"), file: nil)
        #expect(await eventually { !review.isLoading })
        #expect(review.finishLine == nil)
        note(review, "c.py")
        #expect(review.finishLine?.text == "1 note")
        #expect(review.finishLine?.main == .copyNotes)
        #expect(review.finishLine?.menu == [[.clearNotes]])
        review.closeCommit()
        #expect(review.finishLine?.mark == .stopped)
    }

    @Test("vs tells the commits ahead by the base's name, not pushed ones as such, and nothing at none")
    func aheadHint() async throws {
        let shown = try await shown(.workspace) { $0.ahead = 4 }
        #expect(shown.review.aheadHint == "4 commits ahead of main")
        shown.review.compare(.uncommitted)
        #expect(await eventually { !shown.review.isLoading })
        #expect(shown.review.aheadHint == nil)
        let even = try await self.shown(.workspace) { $0.ahead = 0 }
        #expect(even.review.aheadHint == nil)
        let main = try await self.shown(.main) {
            $0.ahead = 1
            $0.refs = [
                BranchRef(name: "origin/main", fullName: "refs/remotes/origin/main", kind: .remote, target: "a")
            ]
        }
        main.review.compare(.sinceBase)
        #expect(await eventually { !main.review.isLoading && main.review.comparison == .sinceBase })
        #expect(main.review.aheadHint == "1 commit not pushed")
    }

    @Test("A stop in a few words, with its conflicts, resolved ones and none")
    func shortSentence() {
        let resolved = GitOperation(
            kind: .merge,
            branch: "fix",
            incoming: "main",
            incomingCommit: "m1",
            unmergedPaths: ["a.py"],
            conflictedPaths: []
        )
        #expect(OperationText.shortSentence(resolved) == "Merging · conflicts resolved")
        var paused = ResolveConflictsTests.rebaseStop(1, of: 2, [])
        #expect(OperationText.shortSentence(paused) == "Rebasing")
        paused.kind = .cherryPick
        #expect(OperationText.shortSentence(paused) == "Cherry-picking")
    }
}
