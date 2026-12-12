import AppKit
import DrakkarUI
import Testing

@Suite("Dragged panel limits")
struct PanelLimitsTests {
    @Test("The sidebar keeps its default width until dragged")
    func sidebarDefault() {
        #expect(PanelLimits.sidebarWidth(nil, totalWidth: 1440) == Metrics.sidebarWidth)
    }

    @Test("A dragged sidebar stays between 200 and 480")
    func sidebarRange() {
        #expect(PanelLimits.sidebarWidth(340, totalWidth: 1440) == 340)
        #expect(PanelLimits.sidebarWidth(90, totalWidth: 1440) == 200)
        #expect(PanelLimits.sidebarWidth(900, totalWidth: 1440) == 480)
    }

    @Test("The sidebar leaves the work area 400 wide, but never gets narrower than 200")
    func sidebarLeavesWorkArea() {
        #expect(PanelLimits.sidebarWidth(480, totalWidth: 760) == 360)
        #expect(PanelLimits.sidebarWidth(300, totalWidth: 500) == 200)
    }

    @Test("The Ask panel is 380 wide until dragged; dragged, it stays between 300 and 560")
    func askPanelRange() {
        #expect(PanelLimits.askPanelWidth(nil, totalWidth: 1440) == 380)
        #expect(PanelLimits.askPanelWidth(420, totalWidth: 1440) == 420)
        #expect(PanelLimits.askPanelWidth(120, totalWidth: 1440) == 300)
        #expect(PanelLimits.askPanelWidth(900, totalWidth: 1440) == 560)
    }

    @Test("The Ask panel leaves the work area 400 wide, but never gets narrower than 300")
    func askPanelLeavesWorkArea() {
        #expect(PanelLimits.askPanelWidth(560, totalWidth: 900) == 500)
        #expect(PanelLimits.askPanelWidth(nil, totalWidth: 740) == 340)
        #expect(PanelLimits.askPanelWidth(nil, totalWidth: 500) == 300)
    }

    @Test("In Review the Ask panel leaves the narrowest header room")
    func askPanelLeavesReviewHeader() {
        let review = Metrics.reviewWorkAreaMinWidth
        #expect(PanelLimits.askPanelWidth(nil, totalWidth: 850, workArea: review) == 850 - review)
        #expect(PanelLimits.askPanelWidth(nil, totalWidth: 780, workArea: review) == 300)
    }

    @Test("The sidebar goes for Ask only when the panel at 300 and the work area do not fit beside it")
    func askHidesSidebar() {
        let review = Metrics.reviewWorkAreaMinWidth
        #expect(PanelLimits.askHidesSidebar(panelsWidth: 780, sidebarWidth: 280, workArea: review))
        #expect(PanelLimits.askHidesSidebar(panelsWidth: 1000, sidebarWidth: 280, workArea: 421))
        #expect(!PanelLimits.askHidesSidebar(panelsWidth: 1000, sidebarWidth: 280, workArea: 420))
        #expect(!PanelLimits.askHidesSidebar(panelsWidth: 1360, sidebarWidth: 280, workArea: review))
    }

    @Test("The Session screen's PROMPTS column is 340 wide until dragged")
    func sessionPromptsDefault() {
        #expect(PanelLimits.sessionPromptsWidth(nil, totalWidth: 1200) == 340)
    }

    @Test("A dragged PROMPTS column stays between 240 and 560")
    func sessionPromptsRange() {
        #expect(PanelLimits.sessionPromptsWidth(420, totalWidth: 1200) == 420)
        #expect(PanelLimits.sessionPromptsWidth(100, totalWidth: 1200) == 240)
        #expect(PanelLimits.sessionPromptsWidth(900, totalWidth: 1200) == 560)
    }

    @Test("The PROMPTS column leaves the conversation 400 wide, but never gets narrower than 240")
    func sessionPromptsLeavesTranscript() {
        #expect(PanelLimits.sessionPromptsWidth(560, totalWidth: 800) == 400)
        #expect(PanelLimits.sessionPromptsWidth(nil, totalWidth: 700) == 300)
        #expect(PanelLimits.sessionPromptsWidth(340, totalWidth: 500) == 240)
    }

    @Test("The Git log keeps its default height, at most half the area, until dragged")
    func gitLogDefault() {
        #expect(PanelLimits.gitLogHeight(nil, areaHeight: 860) == 340)
        #expect(PanelLimits.gitLogHeight(nil, areaHeight: 500) == 250)
    }

    @Test("A dragged Git log is at least 120 tall and leaves 160 above it")
    func gitLogRange() {
        #expect(PanelLimits.gitLogHeight(500, areaHeight: 860) == 500)
        #expect(PanelLimits.gitLogHeight(40, areaHeight: 860) == 120)
        #expect(PanelLimits.gitLogHeight(800, areaHeight: 860) == 700)
    }

    @Test("In a very short area the tab strip and panes keep their room before the log its minimum")
    func gitLogShortArea() {
        #expect(PanelLimits.gitLogHeight(200, areaHeight: 250) == 90)
        #expect(PanelLimits.gitLogHeight(200, areaHeight: 100) == 0)
    }

    @Test("A commit's files take 40% of the details until dragged; both blocks keep their least height")
    func gitCommitFiles() {
        #expect(PanelLimits.gitCommitFiles(share: nil, height: 300) == 210)
        #expect(PanelLimits.gitCommitFiles(share: 0.5, height: 300) == 150)
        #expect(PanelLimits.gitCommitFiles(share: 0.05, height: 300) == 60)
        #expect(PanelLimits.gitCommitFiles(share: 0.95, height: 300) == 220)
        #expect(PanelLimits.gitCommitFiles(share: nil, height: 100) == 20)
        #expect(PanelLimits.gitCommitFiles(share: nil, height: 50) == 0)
    }
}
