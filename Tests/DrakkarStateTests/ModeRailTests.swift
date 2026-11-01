import DrakkarCore
import Testing

@testable import DrakkarState

@MainActor
@Suite("Mode rail")
struct ModeRailTests {
    @Test("Picking another mode switches to it and shows its hidden panel")
    func otherModeShowsPanel() async {
        let (project, _) = await ReviewHarness(ReviewRepository()).open()
        project.isSidebarHidden = true
        project.pick(.files)
        #expect(project.mode == .files)
        #expect(!project.isSidebarHidden)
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
