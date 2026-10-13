import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review mode")
struct ReviewModeTests {
    private static var twoFiles: ReviewRepository {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("a.py"), modifiedDiff("b.py")]
        return repository
    }

    private func loaded(_ review: ReviewStore) async -> Bool {
        await eventually { !review.isLoading && review.selection != nil }
    }

    @Test("Picking a target keeps the mode; each copy comes back on the file selected in it")
    func pickTarget() async throws {
        let harness = ReviewHarness(Self.twoFiles)
        let (project, review) = await harness.open()
        let fix = try #require(project.workspaces.first)
        project.show(.files)
        review.pick(fix)
        #expect(project.mode == .files)
        review.review(fix)
        #expect(project.mode == .review)
        #expect(await loaded(review))
        review.select("b.py")
        #expect(await eventually { review.selection?.file.path == "b.py" })

        review.pick(project.main)
        #expect(project.mode == .review)
        #expect(review.target === project.main)
        #expect(await eventually { review.selection?.file.path == "a.py" })
        #expect(project.reviewPosition == ReviewPosition(target: project.main.path, file: "a.py"))

        review.pick(fix)
        #expect(await eventually { review.selection?.file.path == "b.py" })
        #expect(project.reviewPosition == ReviewPosition(target: fix.path, file: "b.py"))
    }

    @Test("⌘R reviews the copy of the active tab: the workspace's, or your branch for a tab of yours")
    func reviewActiveCopy() async throws {
        let harness = ReviewHarness(Self.twoFiles)
        let (project, review) = await harness.open()
        let fix = try #require(project.workspaces.first)
        project.open(fix)
        #expect(project.mode == .workspaces)
        review.reviewActiveCopy()
        #expect(project.mode == .review)
        #expect(review.target === fix)

        project.openMain()
        #expect(project.mode == .workspaces)
        review.reviewActiveCopy()
        #expect(review.target === project.main)
    }

    @Test("⌘R in the Review mode stays on the target and its file")
    func reviewActiveCopyInReview() async throws {
        let harness = ReviewHarness(Self.twoFiles)
        let (project, review) = await harness.open()
        let fix = try #require(project.workspaces.first)
        project.open(fix)
        review.review(project.main)
        #expect(await loaded(review))
        review.select("b.py")
        #expect(await eventually { review.selection?.file.path == "b.py" })
        review.reviewActiveCopy()
        #expect(review.target === project.main)
        #expect(review.selection?.file.path == "b.py")
    }

    @Test("Sending notes or the status link leaves for the agent's tab; ⌘R comes back to the same file")
    func backFromAgent() async throws {
        let harness = ReviewHarness(Self.twoFiles)
        let (project, review) = await harness.open()
        let fix = try #require(project.workspaces.first)
        project.open(fix)
        review.review(fix)
        #expect(await loaded(review))
        review.select("b.py")
        #expect(await eventually { review.selection?.file.path == "b.py" })
        review.openAgentTab()
        #expect(project.mode == .workspaces)
        #expect(project.activeTab.map(project.workspace(of:)) === fix)
        review.reviewActiveCopy()
        #expect(project.mode == .review)
        #expect(await loaded(review))
        #expect(review.selection?.file.path == "b.py")
    }

    @Test("The mode, the target and its file are saved and come back on the next launch")
    func restore() async throws {
        let harness = ReviewHarness(Self.twoFiles)
        let (project, review) = await harness.open()
        let fix = try #require(project.workspaces.first)
        review.review(fix)
        #expect(await loaded(review))
        review.select("b.py")
        #expect(await eventually { review.selection?.file.path == "b.py" })
        let state = harness.store.snapshot()
        let saved = try #require(state.windows.first?.projects.first)
        #expect(saved.mode == "review")
        #expect(saved.review == ReviewPosition(target: fix.path, file: "b.py"))

        let appState = FakeAppState()
        appState.saved.withLock { $0 = state }
        let again = ReviewHarness(Self.twoFiles, root: harness.root, appState: appState)
        let (restored, restoredReview) = await again.open()
        #expect(restored.mode == .review)
        #expect(restoredReview.target == nil)
        restoredReview.resume()
        #expect(restoredReview.target?.path == fix.path)
        #expect(await eventually { restoredReview.selection?.file.path == "b.py" })
    }

    @Test("Without a saved target the review resumes on your branch")
    func resumeOnMain() async {
        let harness = ReviewHarness(Self.twoFiles)
        let (project, review) = await harness.open()
        review.resume()
        #expect(review.target === project.main)
        #expect(project.mode == .workspaces)
    }

    @Test("A saved layout without a mode, with an unknown one, or from before Review was a mode opens Workspaces")
    func oldLayouts() async {
        let harness = ReviewHarness(Self.twoFiles)
        let (project, _) = await harness.open()
        for mode in [nil, "inbox"] {
            project.show(.files)
            project.restore(ProjectLayout(root: project.project.root, mode: mode))
            #expect(project.mode == .workspaces)
            #expect(project.tabs.allSatisfy { $0.content == .panes })
        }
        project.restore(ProjectLayout(root: project.project.root, mode: "review"))
        #expect(project.mode == .review)
    }

    @Test("A folder without git has no Review mode")
    func plainFolder() async {
        let harness = ReviewHarness(Self.twoFiles)
        let (project, review) = await harness.open()
        project.repository = .plainFolder
        project.show(.review)
        #expect(project.mode == .workspaces)
        review.reviewActiveCopy()
        #expect(project.mode == .workspaces)
        #expect(review.target == nil)
    }
}
