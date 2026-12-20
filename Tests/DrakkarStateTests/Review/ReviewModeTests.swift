import DrakkarServices
import DrakkarTestSupport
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
        project.viewState.show(.sessions)
        review.pick(fix)
        #expect(project.viewState.mode == .sessions)
        review.review(fix)
        #expect(project.viewState.mode == .review)
        #expect(await loaded(review))
        review.select("b.py")
        #expect(await eventually { review.selection?.file.path == "b.py" })

        review.pick(project.main)
        #expect(project.viewState.mode == .review)
        #expect(review.target === project.main)
        #expect(await eventually { review.selection?.file.path == "a.py" })
        #expect(project.viewState.reviewPosition == ReviewPosition(target: project.main.path, file: "a.py"))

        review.pick(fix)
        #expect(await eventually { review.selection?.file.path == "b.py" })
        #expect(project.viewState.reviewPosition == ReviewPosition(target: fix.path, file: "b.py"))
    }

    @Test("Sending notes or the status link leaves for the agent's tab; coming back shows the same file")
    func backFromAgent() async throws {
        let harness = ReviewHarness(Self.twoFiles)
        let (project, review) = await harness.open()
        let fix = try #require(project.workspaces.first)
        project.tabState.open(fix)
        review.review(fix)
        #expect(await loaded(review))
        review.select("b.py")
        #expect(await eventually { review.selection?.file.path == "b.py" })
        review.openAgentTab()
        #expect(project.viewState.mode == .workspaces)
        #expect(project.activeTab.map(project.workspace(of:)) === fix)
        review.review(fix)
        #expect(project.viewState.mode == .review)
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
        let state = harness.store.stateKeeper.snapshot()
        let saved = try #require(state.windows.first?.projects.first)
        #expect(saved.mode == "review")
        #expect(saved.review == ReviewPosition(target: fix.path, file: "b.py"))

        let appState = FakeAppState()
        appState.saved.withLock { $0 = state }
        let again = ReviewHarness(Self.twoFiles, root: harness.root, appState: appState)
        let (restored, restoredReview) = await again.open()
        #expect(restored.viewState.mode == .review)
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
        #expect(project.viewState.mode == .workspaces)
    }

    @Test("A saved layout without a mode, with an unknown one, from before Review, or of Files opens Workspaces")
    func oldLayouts() async {
        let harness = ReviewHarness(Self.twoFiles)
        let (project, _) = await harness.open()
        for mode in [nil, "inbox", "files"] {
            project.viewState.show(.sessions)
            project.restore(ProjectLayout(root: project.project.root, mode: mode))
            #expect(project.viewState.mode == .workspaces)
            #expect(project.tabs.allSatisfy { $0.content == .panes })
        }
        project.restore(ProjectLayout(root: project.project.root, mode: "review"))
        #expect(project.viewState.mode == .review)
    }

    @Test("A folder without git has no Review mode")
    func plainFolder() async {
        let harness = ReviewHarness(Self.twoFiles)
        let (project, review) = await harness.open()
        project.repository = .plainFolder
        project.viewState.show(.review)
        #expect(project.viewState.mode == .workspaces)
        review.review(project.main)
        #expect(project.viewState.mode == .workspaces)
        #expect(review.target == nil)
    }
}
