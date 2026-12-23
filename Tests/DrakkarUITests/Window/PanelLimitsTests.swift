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

    @Test("The Changes panel alone is 320 wide until dragged; dragged, it stays between 280 and 560")
    func changesPanelRange() {
        #expect(PanelLimits.changesPanelWidth(nil, totalWidth: 1440) == 320)
        #expect(PanelLimits.changesPanelWidth(420, totalWidth: 1440) == 420)
        #expect(PanelLimits.changesPanelWidth(120, totalWidth: 1440) == 280)
        #expect(PanelLimits.changesPanelWidth(900, totalWidth: 1440) == 560)
        #expect(PanelLimits.changesPanelWidth(560, totalWidth: 900) == 500)
        #expect(PanelLimits.changesPanelWidth(nil, totalWidth: 500) == 280)
    }

    @Test("Over Ask the Changes panel takes 45% until dragged; each keeps its least height")
    func changesOverAsk() {
        let changes = Metrics.changesPanelMinHeight
        let ask = Metrics.askPanelMinHeight
        #expect(PanelLimits.changesHeight(nil, columnHeight: 800) == 360)
        #expect(PanelLimits.changesHeight(0.6, columnHeight: 800) == 480)
        #expect(PanelLimits.changesHeight(0.05, columnHeight: 800) == changes)
        #expect(PanelLimits.changesHeight(0.95, columnHeight: 800) == 800 - ask - Metrics.borderWidth)
    }

    @Test("A column a point too low for both panels gives no height for Changes")
    func columnTooLowForBoth() {
        let least = Metrics.changesPanelMinHeight + Metrics.askPanelMinHeight + Metrics.borderWidth
        #expect(PanelLimits.changesHeight(nil, columnHeight: least) == Metrics.changesPanelMinHeight)
        #expect(PanelLimits.changesHeight(0.95, columnHeight: least) == Metrics.changesPanelMinHeight)
        #expect(PanelLimits.changesHeight(nil, columnHeight: least - 1) == nil)
    }

    @Test("The sidebar goes for the right column only when its narrowest and the work area do not fit beside it")
    func columnHidesSidebar() {
        #expect(PanelLimits.columnHidesSidebar(panelsWidth: 979, sidebarWidth: 280, narrowest: 300))
        #expect(!PanelLimits.columnHidesSidebar(panelsWidth: 980, sidebarWidth: 280, narrowest: 300))
        #expect(!PanelLimits.columnHidesSidebar(panelsWidth: 960, sidebarWidth: 280, narrowest: 280))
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
