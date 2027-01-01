import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("What the Changes panel shows", .hangGuard)
struct ReviewPanelTests {
    /// Two workspaces, every copy with `a.py` and `b.py` changed.
    private static var repository: ReviewRepository {
        var repository = ReviewRepository()
        repository.workspaces = ["fix", "noon"]
        repository.diffs = [modifiedDiff("a.py"), modifiedDiff("b.py")]
        return repository
    }

    private struct Opened {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
        let fix: WorkspaceModel
        let noon: WorkspaceModel
        let mainTab: TabModel
        let fixTab: TabModel
        let noonTab: TabModel

        /// The copy whose row the sidebar selects.
        var row: WorkspaceModel? { project.activeTab.map(project.workspace(of:)) }
    }

    /// Main and both workspaces with a shell each, that of `fix` in front.
    private func opened() async throws -> Opened {
        let harness = ReviewHarness(Self.repository)
        let (project, review) = await harness.open()
        let fix = try #require(project.workspaces.first { $0.folderName == "fix" })
        let noon = try #require(project.workspaces.first { $0.folderName == "noon" })
        let mainTab = project.tabState.newTab(.shell)
        let noonTab = project.tabState.addTab(in: noon.path, kind: .shell, start: nil)
        let fixTab = project.tabState.addTab(in: fix.path, kind: .shell, start: nil)
        project.tabState.activate(fixTab)
        return Opened(
            harness: harness,
            project: project,
            review: review,
            fix: fix,
            noon: noon,
            mainTab: mainTab,
            fixTab: fixTab,
            noonTab: noonTab
        )
    }

    @Test("Review of a workspace opens the panel on it and brings its last tab forward, from any mode")
    func reviewsWorkspace() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        project.viewState.show(.sessions)
        review.review(opened.noon)
        #expect(project.viewState.mode == .workspaces)
        #expect(project.viewState.isChangesPanelShown)
        #expect(review.target === opened.noon)
        #expect(project.activeTab === opened.noonTab)
        #expect(project.openTabs.count == 3)
    }

    @Test("Review of a workspace without tabs moves the panel alone")
    func reviewsWorkspaceWithoutTabs() async throws {
        let harness = ReviewHarness(Self.repository)
        let (project, review) = await harness.open()
        let fix = try #require(project.workspaces.first)
        let tab = project.tabState.newTab(.shell)
        review.review(fix)
        #expect(review.target === fix)
        #expect(project.activeTab === tab)
        #expect(project.openTabs.count == 1)
    }

    @Test("Picking another target leaves the tab in front, its diff and the selected row")
    func pickMovesOnlyThePanel() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        review.review(opened.fix)
        #expect(await review.showsFirstFile())
        let tab = try #require(project.activeTab)
        let shown = try #require(tab.reviewDiff)

        review.pick(opened.noon)
        #expect(review.target === opened.noon)
        #expect(await eventually { !review.isLoading })
        #expect(review.files.map(\.path) == ["a.py", "b.py"])
        #expect(project.activeTab === tab)
        #expect(tab.reviewDiff == shown)
        #expect(opened.row === opened.fix)
        // The same path is changed in both: the row of the panel is not the file of the tab.
        #expect(review.selectedPath == nil)
        #expect(review.changes(showing: shown)?.copy === opened.fix)
        #expect(review.changes(showing: shown)?.selection(of: "a.py") != nil)

        review.pick(opened.fix)
        #expect(review.selectedPath == "a.py")
    }

    @Test("Picking a target from another mode does not leave it")
    func pickKeepsMode() async throws {
        let opened = try await opened()
        opened.project.viewState.show(.sessions)
        opened.review.pick(opened.noon)
        #expect(opened.project.viewState.mode == .sessions)
        #expect(!opened.project.viewState.isChangesPanelShown)
    }

    @Test("The panel follows the workspace in front; a target picked stays until another workspace comes forward")
    func followsWorkspace() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        project.viewState.showChangesPanel()
        review.followShownCopy()
        #expect(review.target === opened.fix)
        project.tabState.activate(opened.mainTab)
        #expect(review.target === project.main)

        review.pick(opened.noon)
        project.tabState.newTab(.shell)
        #expect(review.target === opened.noon)
        project.tabState.activate(opened.fixTab)
        #expect(review.target === opened.fix)
        project.tabState.activate(opened.noonTab)
        #expect(review.target === opened.noon)
    }

    @Test("A click on the chat in front returns the panel from a worktree of its agent to the chat's own copy")
    func returnsToTheCopyInFront() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        project.viewState.showChangesPanel()
        project.tabState.activate(opened.mainTab)
        review.pick(opened.noon)
        project.tabState.activate(opened.mainTab)
        #expect(review.target === opened.noon)
        review.returnToShownCopy()
        #expect(review.target === project.main)
        project.viewState.toggleChangesPanel()
        review.pick(opened.noon)
        review.returnToShownCopy()
        #expect(review.target === opened.noon)
    }

    @Test("A click on the tab of a diff keeps the panel on the copy picked; one on a chat returns it")
    func diffTabKeepsThePickedCopy() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        review.review(opened.fix)
        review.pick(opened.noon)
        #expect(await review.showsFirstFile())
        let diff = try #require(project.activeTab)
        #expect(project.diffInFront != nil)
        project.tabState.activate(diff)
        project.returnReviewToChatInFront()
        #expect(review.target === opened.noon)
        project.returnReviewToShownCopy()
        #expect(review.target === opened.fix)
        review.pick(opened.noon)
        project.tabState.activate(opened.fixTab)
        project.returnReviewToChatInFront()
        #expect(review.target === opened.fix)
    }

    @Test("A file opened from the target picked keeps the panel on it")
    func fileOfPickedTarget() async throws {
        let opened = try await opened()
        let review = opened.review
        review.review(opened.fix)
        review.pick(opened.noon)
        #expect(await review.showsFirstFile())
        #expect(review.target === opened.noon)
        #expect(opened.row === opened.fix)
        #expect(opened.project.activeTab?.reviewDiff?.copy == opened.noon.path)
    }

    @Test("Hidden, the panel does not follow; shown again, it takes the workspace in front")
    func followsOnceShown() async throws {
        let opened = try await opened()
        let (project, review) = (opened.project, opened.review)
        review.review(opened.fix)
        project.viewState.toggleChangesPanel()
        project.tabState.activate(opened.noonTab)
        #expect(review.target === opened.fix)
        project.viewState.toggleChangesPanel()
        review.followShownCopy()
        #expect(review.target === opened.noon)
    }

    @Test("The panel and its target are saved, and the next launch shows them")
    func restored() async throws {
        let opened = try await opened()
        opened.review.review(opened.fix)
        opened.review.pick(opened.noon)
        let state = opened.harness.store.stateKeeper.snapshot()
        let saved = try #require(state.windows.first?.projects.first)
        #expect(saved.mode == "workspaces")
        #expect(saved.rightPanels == ["changes"])
        #expect(saved.review == ReviewPosition(target: opened.noon.path))

        let appState = FakeAppState()
        appState.saved.withLock { $0 = state }
        let again = ReviewHarness(Self.repository, root: opened.harness.root, appState: appState)
        let (project, review) = await again.open()
        #expect(project.viewState.isChangesPanelShown)
        review.followShownCopy()
        #expect(review.target?.path == opened.noon.path)
        #expect(await eventually { review.files.count == 2 })
    }

    @Test("Without a saved target, or with one that is gone, the panel starts on the copy in front")
    func startsOnShownCopy() async throws {
        let opened = try await opened()
        opened.project.viewState.showChangesPanel()
        opened.project.viewState.reviewPosition = ReviewPosition(target: URL(filePath: "/gone"))
        opened.review.followShownCopy()
        #expect(opened.review.target === opened.fix)

        let harness = ReviewHarness(Self.repository)
        let (project, review) = await harness.open()
        project.viewState.showChangesPanel()
        review.followShownCopy()
        #expect(review.target === project.main)
    }

    @Test("A saved layout without a mode or with one this Drakkar does not know opens Workspaces")
    func unknownModes() async {
        let (project, _) = await ReviewHarness(Self.repository).open()
        for mode in [nil, "inbox", "files", "review"] {
            project.viewState.show(.sessions)
            project.restore(ProjectLayout(root: project.project.root, mode: mode))
            #expect(project.viewState.mode == .workspaces)
            #expect(project.tabs.allSatisfy { $0.content == .panes })
        }
    }

    @Test("A folder without git has no Review: no panel, no target, no tab")
    func plainFolder() async {
        let harness = ReviewHarness(Self.repository)
        let (project, review) = await harness.open()
        project.repository = .plainFolder
        review.review(project.main)
        review.review(project.main, file: "a.py")
        review.pick(project.main)
        #expect(!project.viewState.isChangesPanelShown)
        #expect(review.target == nil)
        #expect(project.tabs.allSatisfy { $0.content == .panes })
    }
}
