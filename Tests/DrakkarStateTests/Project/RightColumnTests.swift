import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The panels right of the work area")
struct RightColumnTests {
    /// What the column shows: `F`iles, `C`hanges, `A`sk.
    private func shown(_ view: ProjectViewState) -> String {
        (view.isFilesPanelShown ? "F" : "") + (view.isChangesPanelShown ? "C" : "") + (view.isAskPanelShown ? "A" : "")
    }

    @Test("Changes and Ask open and close each by itself")
    func independent() async {
        let (project, _) = await ReviewHarness().open()
        let view = project.viewState
        #expect(shown(view).isEmpty)
        view.toggleChangesPanel()
        #expect(shown(view) == "C")
        view.toggleAskPanel()
        #expect(shown(view) == "CA")
        view.toggleChangesPanel()
        #expect(shown(view) == "A")
        view.toggleChangesPanel()
        view.toggleAskPanel()
        #expect(shown(view) == "C")
    }

    @Test("Files shows alone: it takes the column from Changes and Ask, and either of them takes it back")
    func filesAlone() async {
        let (project, _) = await ReviewHarness().open()
        let view = project.viewState
        view.toggleChangesPanel()
        view.toggleAskPanel()
        view.toggleFilesPanel()
        #expect(shown(view) == "F")
        view.toggleAskPanel()
        #expect(shown(view) == "A")
        view.toggleFilesPanel()
        view.toggleChangesPanel()
        #expect(shown(view) == "C")
        view.isFilesPanelShown = false
        #expect(shown(view) == "C")
        view.toggleFilesPanel()
        view.toggleFilesPanel()
        #expect(shown(view).isEmpty)
    }

    @Test("In a window too low for both, Ask covers Changes and closing it brings Changes back")
    func lowWindow() async {
        let (project, _) = await ReviewHarness().open()
        let view = project.viewState
        view.fitsBothPanels = false
        view.toggleChangesPanel()
        #expect(!view.isChangesPanelCovered)
        view.showAskPanel()
        #expect(shown(view) == "CA")
        #expect(view.isChangesPanelCovered)
        view.toggleAskPanel()
        #expect(shown(view) == "C")
        #expect(!view.isChangesPanelCovered)

        view.showAskPanel()
        view.fitsBothPanels = true
        #expect(shown(view) == "CA")
        #expect(!view.isChangesPanelCovered)
    }

    @Test("Covered by Ask, the button of Changes and Review take the column back from it")
    func takesColumnBack() async {
        let (project, review) = await ReviewHarness().open()
        let view = project.viewState
        view.fitsBothPanels = false
        view.toggleChangesPanel()
        view.toggleAskPanel()
        view.toggleChangesPanel()
        #expect(shown(view) == "C")
        view.toggleAskPanel()
        #expect(view.isChangesPanelCovered)
        review.review(project.main)
        #expect(shown(view) == "C")
    }

    @Test("From another mode the button of Changes goes to Workspaces with the panel shown, also when it was open")
    func fromAnotherMode() async {
        let (project, _) = await ReviewHarness().open()
        let view = project.viewState
        view.pick(.sessions)
        view.toggleChangesPanel()
        #expect(view.mode == .workspaces && shown(view) == "C")
        view.pick(.backlog)
        view.toggleChangesPanel()
        #expect(view.mode == .workspaces && shown(view) == "C")
    }

    @Test("A folder without git has no Changes panel")
    func withoutGit() async {
        let (project, _) = await ReviewHarness().open()
        project.repository = .plainFolder
        let view = project.viewState
        view.pick(.sessions)
        view.toggleChangesPanel()
        #expect(view.mode == .sessions && shown(view).isEmpty)
        view.isChangesPanelShown = true
        #expect(shown(view).isEmpty)
        view.showAskPanel()
        #expect(shown(view) == "A")
    }

    @Test("The side panel hidden for the column comes back once both Changes and Ask are closed")
    func sidebarHiddenForColumn() async {
        let (project, _) = await ReviewHarness().open()
        let view = project.viewState
        view.toggleChangesPanel()
        view.toggleAskPanel()
        view.hideSidebarForColumn()
        #expect(view.isSidebarHidden)
        view.toggleAskPanel()
        #expect(view.isSidebarHidden)
        view.toggleChangesPanel()
        #expect(!view.isSidebarHidden)

        view.toggleFilesPanel()
        view.hideSidebarForColumn()
        #expect(!view.isSidebarHidden)
    }

    @Test("Changes and Ask are saved with the project and open again on the next launch; Files is not")
    func savedAndRestored() async throws {
        let harness = ReviewHarness()
        let (project, _) = await harness.open()
        #expect(project.layout().rightPanels == nil)
        project.viewState.toggleFilesPanel()
        #expect(project.layout().rightPanels == nil)
        project.viewState.toggleChangesPanel()
        #expect(project.layout().rightPanels == ["changes"])
        project.viewState.toggleAskPanel()
        #expect(project.layout().rightPanels == ["changes", "ask"])

        let appState = FakeAppState()
        let state = harness.store.stateKeeper.snapshot()
        appState.saved.withLock { $0 = state }
        let (restored, _) = await ReviewHarness(root: harness.root, appState: appState).open()
        #expect(shown(restored.viewState) == "CA")
        withExtendedLifetime(harness) {}
    }

    @Test("Saved names this Drakkar does not know open nothing")
    func unknownNames() async {
        let (project, _) = await ReviewHarness().open()
        project.viewState.toggleAskPanel()
        project.viewState.restoreRightPanels(["files", "timeline"])
        #expect(shown(project.viewState).isEmpty)
        project.viewState.restoreRightPanels(["timeline", "ask"])
        #expect(shown(project.viewState) == "A")
    }
}
