import Testing

@testable import DrakkarUI

@MainActor
@Suite("Title bar double click")
struct TitleBarDoubleClickTests {
    @Test("Desktop & Dock's choice decides: Minimize, Do Nothing, Zoom and Fill")
    func followsSystemChoice() {
        #expect(TitleBarDoubleClick(action: "Minimize", minimizes: false) == .minimize)
        #expect(TitleBarDoubleClick(action: "None", minimizes: true) == .nothing)
        #expect(TitleBarDoubleClick(action: "Maximize", minimizes: true) == .zoom)
        #expect(TitleBarDoubleClick(action: "Fill", minimizes: false) == .zoom)
    }

    @Test("Without a choice the older minimize switch decides, else the window zooms")
    func fallsBackToOlderSwitch() {
        #expect(TitleBarDoubleClick(action: nil, minimizes: true) == .minimize)
        #expect(TitleBarDoubleClick(action: nil, minimizes: false) == .zoom)
    }
}
