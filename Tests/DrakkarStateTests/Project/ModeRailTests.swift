import Testing

@testable import DrakkarState

@MainActor
@Suite("Mode rail")
struct ModeRailTests {
    @Test("Picking another mode switches to it and shows its hidden panel")
    func otherModeShowsPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        project.viewState.isSidebarHidden = true
        project.viewState.pick(.review)
        #expect(project.viewState.mode == .review)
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
        project.viewState.pick(.review)
        project.viewState.toggleFilesPanel()
        #expect(project.viewState.mode == .workspaces && project.viewState.isFilesPanelShown)
        project.viewState.pick(.sessions)
        project.viewState.toggleFilesPanel()
        #expect(project.viewState.mode == .workspaces && project.viewState.isFilesPanelShown)
    }

    @Test("Ask shows and hides in Workspaces and in Review; from another mode it goes to Workspaces with it shown")
    func askPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        #expect(!project.viewState.isAskPanelShown)
        project.viewState.toggleAskPanel()
        #expect(project.viewState.mode == .workspaces && project.viewState.isAskPanelShown)
        project.viewState.pick(.review)
        #expect(project.viewState.isAskPanelShown)
        project.viewState.toggleAskPanel()
        #expect(project.viewState.mode == .review && !project.viewState.isAskPanelShown)
        project.viewState.toggleAskPanel()
        #expect(project.viewState.mode == .review && project.viewState.isAskPanelShown)
        project.viewState.pick(.backlog)
        project.viewState.toggleAskPanel()
        #expect(project.viewState.mode == .workspaces && project.viewState.isAskPanelShown)
    }

    @Test("Files and Ask share one slot: showing one hides the other")
    func oneRightPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        project.viewState.toggleFilesPanel()
        project.viewState.toggleAskPanel()
        #expect(project.viewState.isAskPanelShown && !project.viewState.isFilesPanelShown)
        project.viewState.toggleFilesPanel()
        #expect(project.viewState.isFilesPanelShown && !project.viewState.isAskPanelShown)
        project.viewState.isFilesPanelShown = false
        #expect(!project.viewState.isFilesPanelShown && !project.viewState.isAskPanelShown)
        project.viewState.isAskPanelShown = true
        project.viewState.isFilesPanelShown = false
        #expect(project.viewState.isAskPanelShown)
    }

    @Test("The side panel Ask hid for room comes back when Ask closes; one the user hid or showed meanwhile stays")
    func sidebarHiddenForAsk() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        project.viewState.hideSidebarForAsk()
        #expect(!project.viewState.isSidebarHidden)
        project.viewState.toggleAskPanel()
        project.viewState.hideSidebarForAsk()
        #expect(project.viewState.isSidebarHidden)
        project.viewState.toggleAskPanel()
        #expect(!project.viewState.isAskPanelShown && !project.viewState.isSidebarHidden)

        project.viewState.toggleAskPanel()
        project.viewState.hideSidebarForAsk()
        project.viewState.toggleFilesPanel()
        #expect(project.viewState.isFilesPanelShown && !project.viewState.isSidebarHidden)

        project.viewState.toggleAskPanel()
        project.viewState.hideSidebarForAsk()
        project.viewState.toggleSidebar()
        project.viewState.toggleSidebar()
        #expect(project.viewState.isSidebarHidden)
        project.viewState.toggleAskPanel()
        #expect(project.viewState.isSidebarHidden)

        project.viewState.toggleAskPanel()
        project.viewState.hideSidebarForAsk()
        project.viewState.pick(.review)
        #expect(!project.viewState.isSidebarHidden)
        project.viewState.hideSidebarForAsk()
        project.viewState.toggleAskPanel()
        #expect(project.viewState.mode == .review && !project.viewState.isSidebarHidden)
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

    @Test("Review in a folder without git changes neither the mode nor the panel")
    func reviewWithoutGit() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        project.repository = .plainFolder
        project.viewState.isSidebarHidden = true
        project.viewState.pick(.review)
        #expect(project.viewState.mode == .workspaces)
        #expect(project.viewState.isSidebarHidden)
    }
}
