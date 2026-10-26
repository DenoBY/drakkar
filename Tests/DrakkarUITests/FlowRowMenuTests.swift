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

    @Test("A menu opens below the pointer, above it when it does not fit, and keeps inside the page")
    func menuStaysOnPage() {
        let page = CGSize(width: 800, height: 600)
        let menu = CGSize(width: 220, height: 160)
        let edge = FlowsSettingsMetrics.menuEdge
        #expect(
            SettingsFlowsPage.contextOrigin(at: CGPoint(x: 100, y: 100), size: menu, in: page)
                == CGSize(width: 100, height: 100)
        )
        // The bottom row: up from the pointer.
        #expect(
            SettingsFlowsPage.contextOrigin(at: CGPoint(x: 100, y: 560), size: menu, in: page)
                == CGSize(width: 100, height: 400)
        )
        // Near the right edge: shifted left.
        #expect(
            SettingsFlowsPage.contextOrigin(at: CGPoint(x: 700, y: 100), size: menu, in: page)
                == CGSize(width: 800 - 220 - edge, height: 100)
        )
        // Too tall either way: from the top edge.
        let tall = CGSize(width: 220, height: 590)
        #expect(
            SettingsFlowsPage.contextOrigin(at: CGPoint(x: 100, y: 300), size: tall, in: page)
                == CGSize(width: 100, height: edge)
        )
    }
}
