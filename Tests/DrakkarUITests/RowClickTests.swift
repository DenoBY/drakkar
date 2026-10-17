import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Row clicks")
struct RowClickTests {
    private func event(
        _ type: NSEvent.EventType,
        clicks: Int = 1,
        flags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type,
                location: NSPoint(x: 20, y: 10),
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: clicks,
                pressure: 1
            )
        )
    }

    @Test("A sidebar row opens on a click that starts on it, not on a stray release or a double-click's second click")
    func workspaceRow() throws {
        let row = WorkspaceRowView()
        row.frame = NSRect(x: 0, y: 0, width: 240, height: 44)
        var opened = 0
        row.onOpen = { opened += 1 }

        row.mouseUp(with: try event(.leftMouseUp))
        #expect(opened == 0)

        row.mouseDown(with: try event(.leftMouseDown, clicks: 2))
        row.mouseUp(with: try event(.leftMouseUp, clicks: 2))
        #expect(opened == 0)

        row.mouseDown(with: try event(.leftMouseDown))
        row.mouseUp(with: try event(.leftMouseUp))
        #expect(opened == 1)
        row.mouseUp(with: try event(.leftMouseUp))
        #expect(opened == 1)
    }

    @Test("A ⌃-click on a sidebar row opens its menu and does not open the row")
    func controlClick() throws {
        let workspace = WorkspaceRowView()
        let group = WorktreeGroupRow()
        let copy = AgentCopyRow()
        var opened = 0
        var menus = 0
        workspace.onOpen = { opened += 1 }
        group.onToggle = { opened += 1 }
        copy.onOpen = { opened += 1 }
        for row in [workspace, group, copy] as [NSView] {
            row.frame = NSRect(x: 0, y: 0, width: 240, height: 44)
        }
        workspace.onMenu = { _ in menus += 1 }
        group.onMenu = { _ in menus += 1 }
        copy.onMenu = { _ in menus += 1 }

        for row in [workspace, group, copy] as [NSView] {
            row.mouseDown(with: try event(.leftMouseDown, flags: .control))
            row.mouseUp(with: try event(.leftMouseUp, flags: .control))
        }
        #expect(menus == 3)
        #expect(opened == 0)

        for row in [workspace, group, copy] as [NSView] {
            row.mouseDown(with: try event(.leftMouseDown))
            row.mouseUp(with: try event(.leftMouseUp))
        }
        #expect(opened == 3)
        #expect(menus == 3)
    }

    @Test("The empty state's buttons take no press from a double-click's second click; other buttons still do")
    func emptyStateButton() throws {
        var presses = 0
        let button = ChromeButton("New shell tab", style: .secondary) { presses += 1 }
        button.frame = NSRect(x: 0, y: 0, width: 120, height: 28)
        button.mouseDown(with: try event(.leftMouseDown, clicks: 2))
        button.mouseUp(with: try event(.leftMouseUp, clicks: 2))
        #expect(presses == 1)

        button.ignoresRepeatClicks = true
        button.mouseDown(with: try event(.leftMouseDown, clicks: 2))
        button.mouseUp(with: try event(.leftMouseUp, clicks: 2))
        #expect(presses == 1)
        button.mouseDown(with: try event(.leftMouseDown))
        button.mouseUp(with: try event(.leftMouseUp))
        #expect(presses == 2)
    }
}
