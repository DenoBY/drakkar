import AppKit
import DrakkarCore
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

    @Test("A pressed button drops its fill on a release that misses it, and a drag from elsewhere presses nothing")
    func releaseElsewhere() async throws {
        var presses = 0
        let button = ChromeButton("New workspace", icon: .plus, style: .row) { presses += 1 }
        button.frame = NSRect(x: 0, y: 0, width: 240, height: 32)
        let blank = NSPoint(x: 230, y: 16)
        #expect(try color(of: button, at: blank).alphaComponent == 0)

        button.mouseDown(with: try event(.leftMouseDown))
        #expect(matches(try color(of: button, at: blank), Theme.Color.surfaceSelected))
        // NSApp stays nil until something asks for the shared application, which another test may not have done yet.
        NSApplication.shared.sendEvent(try event(.leftMouseUp))
        try await Task.sleep(for: .milliseconds(50))
        #expect(try color(of: button, at: blank).alphaComponent == 0)

        button.mouseDragged(with: try event(.leftMouseDragged))
        #expect(try color(of: button, at: blank).alphaComponent == 0)
        #expect(presses == 0)
    }

    /// The colour drawn at `point` (in the view's flipped points), in sRGB.
    private func color(of view: NSView, at point: NSPoint) throws -> NSColor {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let pixel = try #require(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)))
        return try #require(pixel.usingColorSpace(.sRGB))
    }

    private func matches(_ color: NSColor, _ token: RGBA) -> Bool {
        let tolerance = 2.0 / 255
        return abs(color.redComponent - token.red) <= tolerance
            && abs(color.greenComponent - token.green) <= tolerance
            && abs(color.blueComponent - token.blue) <= tolerance
    }
}
