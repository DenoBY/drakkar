import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The menu of a row of Settings › Flows without a mouse")
struct FlowRowMenuTests {
    @Test("VoiceOver's Show Menu opens the row's menu near its bottom left and names the row")
    func showMenu() {
        let view = FlowRowMenuView(frame: NSRect(x: 0, y: 0, width: 200, height: 38))
        view.label = "Menu for Run swift test"
        var opened: [CGPoint] = []
        view.open = { opened.append($0) }
        #expect(view.isAccessibilityElement())
        #expect(view.accessibilityLabel() == "Menu for Run swift test")
        #expect(view.accessibilityPerformShowMenu())
        #expect(opened == [CGPoint(x: 40, y: 34)])
    }

    @Test("A left click passes to the row under it; nothing to open without a menu")
    func leftClickPasses() {
        let view = FlowRowMenuView(frame: NSRect(x: 0, y: 0, width: 200, height: 38))
        // No event is being handled: hit testing finds the row under the area, not the area.
        #expect(view.hitTest(NSPoint(x: 10, y: 10)) == nil)
        #expect(!view.accessibilityPerformShowMenu())
    }
}
