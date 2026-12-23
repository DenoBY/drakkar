import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Ask beside a diff in a tab", .hangGuard)
struct AskDiffTests {
    private struct Opened {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
        let fix: WorkspaceModel
    }

    /// The changes of `fix` in the panel over your branch's row, `a.py` in the preview tab.
    private func opened(_ diffs: [FileDiff] = [modifiedDiff("a.py"), modifiedDiff("b.py")]) async throws -> Opened {
        var repository = ReviewRepository()
        repository.diffs = diffs
        repository.commitDiffs["a41c"] = [modifiedDiff("a.py")]
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        let fix = try #require(project.workspaces.first)
        project.tabState.newTab(.shell)
        review.pick(fix)
        #expect(await review.showsFirstFile())
        return Opened(harness: harness, project: project, review: review, fix: fix)
    }

    @Test("The panel is about the copy of the diff in front, not of the row; with a terminal, of its tab")
    func copyOfTheDiff() async throws {
        let opened = try await opened()
        let project = opened.project
        #expect(project.activeTab?.workspacePath == project.main.path)
        #expect(project.ask.copy == opened.fix.path)
        project.tabState.newTab(.shell)
        #expect(project.ask.copy == project.main.path)
        // The panel's target is not what Ask is about.
        opened.review.pick(opened.fix)
        #expect(project.ask.copy == project.main.path)
    }

    @Test("The next file in the preview tab changes the file asked about and drops the lines of the one before")
    func nextFile() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        let copy = opened.fix.path
        #expect(project.ask.liveCode(in: copy) == AskCode(path: "a.py"))
        let lines = AskCode(path: "a.py", lines: 1...2, text: "one\nnew")
        project.ask.select(lines, in: copy)
        #expect(project.ask.liveCode(in: copy) == lines)

        review.select("b.py")
        #expect(await eventually { review.selection?.file.path == "b.py" })
        #expect(project.ask.liveCode(in: copy) == AskCode(path: "b.py"))
        project.viewState.pick(.sessions)
        #expect(project.ask.liveCode(in: copy) == nil)
    }

    @Test("A deleted file and a file of a commit are not asked about")
    func withoutFile() async throws {
        let gone = FileDiff(change: FileChange(path: "gone.py", kind: .deleted), hunks: [])
        let deleted = try await opened([gone])
        #expect(deleted.review.selection?.file.kind == .deleted)
        #expect(deleted.project.fileInFront == nil)

        let opened = try await opened()
        #expect(opened.project.fileInFront?.code == AskCode(path: "a.py"))
        #expect(opened.project.fileInFront?.copy == opened.fix.path)
        opened.review.review(opened.fix, commit: commit("a41c", "Add a"), file: "a.py")
        #expect(await eventually { opened.review.selection?.commit == "a41c" })
        #expect(opened.project.fileInFront == nil)
        opened.project.tabState.openCommitFile(CommitFileTab(hash: "a41c", path: "a.py", subject: "Add a"))
        #expect(opened.project.fileInFront == nil)
    }
}
