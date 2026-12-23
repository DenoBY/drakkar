import Testing

@testable import DrakkarState

@MainActor
@Suite("Mode rail")
struct ModeRailTests {
    @Test("Picking another mode switches to it and shows its hidden panel")
    func otherModeShowsPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        project.viewState.isSidebarHidden = true
        project.viewState.pick(.backlog)
        #expect(project.viewState.mode == .backlog)
        #expect(!project.viewState.isSidebarHidden)
    }

    @Test("⇧⌘E shows and hides the Files panel in Workspaces; from another mode it goes to Workspaces with it shown")
    func filesPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        #expect(!project.viewState.isFilesPanelShown)
        project.viewState.toggleFilesPanel()
        #expect(project.viewState.mode == .workspaces && project.viewState.isFilesPanelShown)
        project.viewState.toggleFilesPanel()
        #expect(!project.viewState.isFilesPanelShown)
        project.viewState.pick(.backlog)
        project.viewState.toggleFilesPanel()
        #expect(project.viewState.mode == .workspaces && project.viewState.isFilesPanelShown)
        project.viewState.pick(.sessions)
        project.viewState.toggleFilesPanel()
        #expect(project.viewState.mode == .workspaces && project.viewState.isFilesPanelShown)
    }

    @Test("Ask shows and hides in Workspaces; from another mode it goes to Workspaces with it shown")
    func askPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        #expect(!project.viewState.isAskPanelShown)
        project.viewState.toggleAskPanel()
        #expect(project.viewState.mode == .workspaces && project.viewState.isAskPanelShown)
        project.viewState.toggleAskPanel()
        #expect(project.viewState.mode == .workspaces && !project.viewState.isAskPanelShown)
        project.viewState.toggleAskPanel()
        project.viewState.pick(.backlog)
        project.viewState.toggleAskPanel()
        #expect(project.viewState.mode == .workspaces && project.viewState.isAskPanelShown)
    }

    @Test("The side panel Ask hid for room comes back when Ask closes; one the user hid or showed meanwhile stays")
    func sidebarHiddenForAsk() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        project.viewState.hideSidebarForColumn()
        #expect(!project.viewState.isSidebarHidden)
        project.viewState.toggleAskPanel()
        project.viewState.hideSidebarForColumn()
        #expect(project.viewState.isSidebarHidden)
        project.viewState.toggleAskPanel()
        #expect(!project.viewState.isAskPanelShown && !project.viewState.isSidebarHidden)

        project.viewState.toggleAskPanel()
        project.viewState.hideSidebarForColumn()
        project.viewState.toggleFilesPanel()
        #expect(project.viewState.isFilesPanelShown && !project.viewState.isSidebarHidden)

        project.viewState.toggleAskPanel()
        project.viewState.hideSidebarForColumn()
        project.viewState.toggleSidebar()
        project.viewState.toggleSidebar()
        #expect(project.viewState.isSidebarHidden)
        project.viewState.toggleAskPanel()
        #expect(project.viewState.isSidebarHidden)

        project.viewState.toggleAskPanel()
        project.viewState.hideSidebarForColumn()
        project.viewState.pick(.backlog)
        #expect(!project.viewState.isSidebarHidden)
        project.viewState.hideSidebarForColumn()
        #expect(!project.viewState.isSidebarHidden)
    }

    @Test("Picking the current mode with a panel hides and shows the panel")
    func currentModeTogglesPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        project.viewState.pick(.workspaces)
        #expect(project.viewState.mode == .workspaces)
        #expect(project.viewState.isSidebarHidden)
        project.viewState.pick(.workspaces)
        #expect(!project.viewState.isSidebarHidden)
    }

    @Test("Picking Sessions or Backlog again and ⌘B there change nothing")
    func modesWithoutPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        for mode in [WorkMode.sessions, .backlog] {
            project.viewState.pick(mode)
            project.viewState.pick(mode)
            #expect(project.viewState.mode == mode)
            #expect(!project.viewState.isSidebarHidden)
            project.viewState.toggleSidebar()
            #expect(!project.viewState.isSidebarHidden)
        }
    }
}
