import Testing

@testable import DrakkarState

@MainActor
@Suite("Mode rail")
struct ModeRailTests {
    @Test("Picking another mode switches to it and shows its hidden panel")
    func otherModeShowsPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        project.isSidebarHidden = true
        project.pick(.review)
        #expect(project.mode == .review)
        #expect(!project.isSidebarHidden)
    }

    @Test("⇧⌘E shows and hides the Files panel in Workspaces; from another mode it goes to Workspaces with it shown")
    func filesPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        #expect(!project.isFilesPanelShown)
        project.toggleFilesPanel()
        #expect(project.mode == .workspaces && project.isFilesPanelShown)
        project.toggleFilesPanel()
        #expect(!project.isFilesPanelShown)
        project.pick(.review)
        project.toggleFilesPanel()
        #expect(project.mode == .workspaces && project.isFilesPanelShown)
        project.pick(.sessions)
        project.toggleFilesPanel()
        #expect(project.mode == .workspaces && project.isFilesPanelShown)
    }

    @Test("Ask shows and hides in Workspaces and in Review; from another mode it goes to Workspaces with it shown")
    func askPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        #expect(!project.isAskPanelShown)
        project.toggleAskPanel()
        #expect(project.mode == .workspaces && project.isAskPanelShown)
        project.pick(.review)
        #expect(project.isAskPanelShown)
        project.toggleAskPanel()
        #expect(project.mode == .review && !project.isAskPanelShown)
        project.toggleAskPanel()
        #expect(project.mode == .review && project.isAskPanelShown)
        project.pick(.backlog)
        project.toggleAskPanel()
        #expect(project.mode == .workspaces && project.isAskPanelShown)
    }

    @Test("Files and Ask share one slot: showing one hides the other")
    func oneRightPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        project.toggleFilesPanel()
        project.toggleAskPanel()
        #expect(project.isAskPanelShown && !project.isFilesPanelShown)
        project.toggleFilesPanel()
        #expect(project.isFilesPanelShown && !project.isAskPanelShown)
        project.isFilesPanelShown = false
        #expect(!project.isFilesPanelShown && !project.isAskPanelShown)
        project.isAskPanelShown = true
        project.isFilesPanelShown = false
        #expect(project.isAskPanelShown)
    }

    @Test("The side panel Ask hid for room comes back when Ask closes; one the user hid or showed meanwhile stays")
    func sidebarHiddenForAsk() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        project.hideSidebarForAsk()
        #expect(!project.isSidebarHidden)
        project.toggleAskPanel()
        project.hideSidebarForAsk()
        #expect(project.isSidebarHidden)
        project.toggleAskPanel()
        #expect(!project.isAskPanelShown && !project.isSidebarHidden)

        project.toggleAskPanel()
        project.hideSidebarForAsk()
        project.toggleFilesPanel()
        #expect(project.isFilesPanelShown && !project.isSidebarHidden)

        project.toggleAskPanel()
        project.hideSidebarForAsk()
        project.toggleSidebar()
        project.toggleSidebar()
        #expect(project.isSidebarHidden)
        project.toggleAskPanel()
        #expect(project.isSidebarHidden)

        project.toggleAskPanel()
        project.hideSidebarForAsk()
        project.pick(.review)
        #expect(!project.isSidebarHidden)
        project.hideSidebarForAsk()
        project.toggleAskPanel()
        #expect(project.mode == .review && !project.isSidebarHidden)
    }

    @Test("Picking the current mode with a panel hides and shows the panel")
    func currentModeTogglesPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        project.pick(.workspaces)
        #expect(project.mode == .workspaces)
        #expect(project.isSidebarHidden)
        project.pick(.workspaces)
        #expect(!project.isSidebarHidden)
    }

    @Test("Picking Sessions or Backlog again and ⌘B there change nothing")
    func modesWithoutPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        for mode in [WorkMode.sessions, .backlog] {
            project.pick(mode)
            project.pick(mode)
            #expect(project.mode == mode)
            #expect(!project.isSidebarHidden)
            project.toggleSidebar()
            #expect(!project.isSidebarHidden)
        }
    }

    @Test("Review in a folder without git changes neither the mode nor the panel")
    func reviewWithoutGit() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        project.repository = .plainFolder
        project.isSidebarHidden = true
        project.pick(.review)
        #expect(project.mode == .workspaces)
        #expect(project.isSidebarHidden)
    }
}
