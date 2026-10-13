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

    @Test("Review's CHANGED FILES keeps its default 240 until dragged")
    func reviewFilesDefault() {
        #expect(PanelLimits.reviewFilesWidth(nil, totalWidth: 1160) == 240)
    }

    @Test("A dragged CHANGED FILES column stays between 160 and 560")
    func reviewFilesRange() {
        #expect(PanelLimits.reviewFilesWidth(360, totalWidth: 1160) == 360)
        #expect(PanelLimits.reviewFilesWidth(60, totalWidth: 1160) == 160)
        #expect(PanelLimits.reviewFilesWidth(900, totalWidth: 1160) == 560)
    }

    @Test("CHANGED FILES leaves the diff 400 wide, but never gets narrower than 160")
    func reviewFilesLeaveDiff() {
        #expect(PanelLimits.reviewFilesWidth(560, totalWidth: 800) == 400)
        #expect(PanelLimits.reviewFilesWidth(nil, totalWidth: 600) == 200)
        #expect(PanelLimits.reviewFilesWidth(300, totalWidth: 480) == 160)
    }
}
