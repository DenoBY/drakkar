import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Where a menu opened from a menu row goes")
struct PopupPlacementTests {
    private let window: NSWindow = {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }()

    private let bounds = NSRect(x: 0, y: 0, width: 900, height: 600)

    private func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: code
            )
        )
    }

    /// A menu like the branch menu, at `x`, whose one row reports where its own menu goes.
    private func branchMenu(at x: CGFloat, _ picked: @escaping (PopupMenu.Placement) -> Void) -> PopupMenu {
        var item = MenuItem("feature/bots", icon: .branch)
        item.menuAction = picked
        let menu = PopupMenu([.item(item)], width: 300, searchPlaceholder: "Search branches")
        menu.show(in: window, anchor: nil, placement: .at(NSPoint(x: x, y: 400)))
        menu.layoutSubtreeIfNeeded()
        return menu
    }

    private func rows(in view: NSView) -> [MenuRowView] {
        view.subviews.flatMap { ($0 as? MenuRowView).map { [$0] } ?? rows(in: $0) }
    }

    /// Shows a menu of the branch's actions where `placement` says; returns its frame and the row's,
    /// in the overlay host.
    private func showActions(_ placement: PopupMenu.Placement, row: NSRect) throws -> (menu: NSRect, row: NSRect) {
        let actions = PopupMenu([.item(MenuItem("Checkout…")), .item(MenuItem("Show in Git log"))], width: 250)
        actions.show(in: window, anchor: nil, placement: placement)
        defer { actions.close() }
        let host = try #require(actions.superview)
        #expect(host.bounds.contains(actions.frame))
        return (actions.frame, host.convert(row, from: nil))
    }

    @Test("Beside a row: to its left when there is room, else to its right, else under it")
    func besideTheRow() {
        let row = NSRect(x: 400, y: 100, width: 300, height: 28)
        #expect(PopupMenu.origin(beside: row, width: 200, in: bounds) == NSPoint(x: 190, y: 94))
        let nearLeft = NSRect(x: 100, y: 100, width: 300, height: 28)
        #expect(PopupMenu.origin(beside: nearLeft, width: 200, in: bounds) == NSPoint(x: 410, y: 94))
        let wide = NSRect(x: 100, y: 100, width: 650, height: 28)
        #expect(PopupMenu.origin(beside: wide, width: 200, in: bounds) == NSPoint(x: 100, y: 132))
    }

    @Test("↵ on a row hands its frame to the menu it opens, which sits to the row's left inside the window")
    func returnOpensBesideTheRow() throws {
        var placements: [PopupMenu.Placement] = []
        let menu = branchMenu(at: 500) { placements.append($0) }
        let row = try #require(rows(in: menu).first)
        let frame = row.convert(row.bounds, to: nil)
        menu.keyDown(with: try key(36, "\r"))
        #expect(menu.superview == nil)
        #expect(placements == [.beside(frame)])
        let shown = try showActions(.beside(frame), row: frame)
        #expect(shown.menu.maxX <= shown.row.minX)
    }

    @Test("↵ on a row near the window's left edge opens its menu to the row's right, inside the window")
    func returnNearTheLeftEdge() throws {
        var placements: [PopupMenu.Placement] = []
        let menu = branchMenu(at: 20) { placements.append($0) }
        let row = try #require(rows(in: menu).first)
        let frame = row.convert(row.bounds, to: nil)
        menu.keyDown(with: try key(36, "\r"))
        #expect(placements == [.beside(frame)])
        let shown = try showActions(.beside(frame), row: frame)
        #expect(shown.menu.minX >= shown.row.maxX)
    }

    @Test("A click on a row opens its menu at the pointer")
    func clickOpensAtThePointer() throws {
        var placements: [PopupMenu.Placement] = []
        let menu = branchMenu(at: 500) { placements.append($0) }
        let row = try #require(rows(in: menu).first)
        row.onPick?(false)
        #expect(placements == [.at(window.mouseLocationOutsideOfEventStream)])
    }
}
