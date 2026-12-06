import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("A branch's actions as a submenu of the branch menu")
struct PopupPlacementTests {
    /// A plain window on a display, which nothing orders in: a submenu goes on the window's display, and
    /// beside an ``OffscreenWindow`` it would land on the main display, away from its menu.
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

    private func key(_ code: UInt16, _ characters: String = "") throws -> NSEvent {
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

    // MARK: - Where it goes

    /// A screen 1440 × 900 with the menu bar taken off, in screen coordinates (y up).
    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 875)
    private let size = NSSize(width: 240, height: 160)

    private func frame(menu: NSRect, rowTop: CGFloat, side: SubmenuPlacement.Side) -> NSRect {
        let row = NSRect(x: menu.minX + 6, y: rowTop - 28, width: menu.width - 12, height: 28)
        return SubmenuPlacement(side: side, gap: -2).frame(beside: row, of: menu, size: size, on: screen)
    }

    @Test("On the right of the menu, overlapping its edge by 2, the header level with the row")
    func right() {
        let menu = NSRect(x: 600, y: 300, width: 400, height: 500)
        #expect(frame(menu: menu, rowTop: 700, side: .right) == NSRect(x: 998, y: 546, width: 240, height: 160))
    }

    @Test("Without room on the screen's right, on the menu's left; past the window's edge is fine")
    func flipsLeft() {
        let menu = NSRect(x: 1100, y: 300, width: 400, height: 500)
        #expect(frame(menu: menu, rowTop: 700, side: .right) == NSRect(x: 862, y: 546, width: 240, height: 160))
        let left = NSRect(x: 100, y: 300, width: 400, height: 500)
        #expect(frame(menu: left, rowTop: 700, side: .left) == NSRect(x: 498, y: 546, width: 240, height: 160))
    }

    @Test("Near the screen's bottom it moves up until it fits")
    func movesUp() {
        let menu = NSRect(x: 600, y: 0, width: 400, height: 500)
        #expect(frame(menu: menu, rowTop: 60, side: .right).minY == 0)
    }

    @Test("A split button's menu opens 6 above it, its right edge on the button's")
    func aboveTrailing() throws {
        let anchor = NSRect(x: 500, y: 40, width: 180, height: 32)
        let menu = PopupMenu([.item(MenuItem("claude"))], width: 240)
        menu.show(in: window, anchor: anchor, placement: .aboveTrailing)
        let frame = try onScreen(menu)
        let button = window.convertToScreen(anchor)
        #expect(frame.maxX == button.maxX)
        #expect(frame.minY == button.maxY + 6)
    }

    // MARK: - How it behaves

    /// A menu like the branch menu: a search field, two branch rows whose actions open on the right.
    private final class Branches {
        private(set) var menu = PopupMenu([], width: 400)
        var children: [PopupMenu] = []
        var picked: [String] = []
        var starred: Set<String> = []

        init(in window: NSWindow) {
            var rows: [MenuEntry] = []
            for name in ["main", "feature/x"] {
                var item = MenuItem(name, icon: .branch)
                item.showsMore = true
                item.star = MenuStar(
                    isOn: { [unowned self] in self.starred.contains(name) },
                    isCurrent: false,
                    toggle: {}
                )
                item.submenu = { [unowned self] in self.actions(of: name) }
                rows.append(.item(item))
            }
            let menu = PopupMenu(rows, width: 400, searchPlaceholder: "Search branches and actions")
            menu.submenuPlacement = .overlappingRight
            menu.opensSubmenusOnHover = false
            menu.show(in: window, anchor: nil, placement: .at(NSPoint(x: 100, y: 500)))
            menu.layoutSubtreeIfNeeded()
            self.menu = menu
        }

        private func actions(of name: String) -> PopupMenu {
            var favourite = MenuItem("Add to favourites") { [unowned self] in self.starred.insert(name) }
            favourite.keepsParentMenuOpen = true
            let child = PopupMenu(
                [
                    .header("BRANCH", trailing: name),
                    .item(MenuItem("Checkout") { [unowned self] in self.picked.append("Checkout \(name)") }),
                    .item(MenuItem("Show in Git log")),
                    .divider,
                    .item(favourite),
                ],
                width: 240
            )
            children.append(child)
            return child
        }
    }

    private func rows(in view: NSView) -> [MenuRowView] {
        view.subviews.flatMap { ($0 as? MenuRowView).map { [$0] } ?? rows(in: $0) }
    }

    private func row(_ title: String, of menu: PopupMenu) throws -> MenuRowView {
        try #require(rows(in: menu).first { $0.item.title == title })
    }

    private func onScreen(_ view: NSView) throws -> NSRect {
        let window = try #require(view.window)
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    /// Runs a key the branch menu's search field got.
    private func type(_ selector: Selector, in menu: PopupMenu) -> Bool {
        menu.control(NSTextField(), textView: NSTextView(), doCommandBy: selector)
    }

    @Test("A click on a branch keeps the branch menu open, the row highlighted, its actions beside, level with it")
    func click() throws {
        let branches = Branches(in: window)
        let menu = branches.menu
        let main = try row("main", of: menu)
        main.onPick?(false)
        let actions = try #require(branches.children.last)
        #expect(menu.superview != nil && actions.superview != nil)
        #expect(main.isHighlighted)
        let menuFrame = try onScreen(menu)
        let actionsFrame = try onScreen(actions)
        #expect(actionsFrame.minX == menuFrame.maxX - 2 || actionsFrame.maxX == menuFrame.minX + 2)
        #expect(abs(actionsFrame.maxY - 6 - (try onScreen(main)).maxY) < 0.5)
    }

    @Test("The search keeps the keyboard: arrows and ↩ go to the actions, Esc and ← close only them")
    func keys() throws {
        let branches = Branches(in: window)
        let menu = branches.menu
        try row("main", of: menu).onPick?(false)
        let first = try #require(branches.children.last)
        #expect(type(#selector(NSResponder.cancelOperation(_:)), in: menu))
        #expect(first.superview == nil && menu.superview != nil)
        #expect(try row("main", of: menu).isHighlighted)
        menu.keyDown(with: try key(36, "\r"))
        let second = try #require(branches.children.last)
        #expect(second !== first && second.superview != nil)
        #expect(type(#selector(NSResponder.moveLeft(_:)), in: menu))
        #expect(second.superview == nil && menu.superview != nil)
        #expect(type(#selector(NSResponder.moveRight(_:)), in: menu))
        let third = try #require(branches.children.last)
        #expect(third !== second && third.superview != nil)
        #expect(type(#selector(NSResponder.moveDown(_:)), in: menu))
        #expect(type(#selector(NSResponder.moveUp(_:)), in: menu))
        #expect(type(#selector(NSResponder.insertNewline(_:)), in: menu))
        #expect(branches.picked == ["Checkout main"])
        #expect(third.superview == nil && menu.superview == nil)
    }

    @Test("Add to favourites closes only the actions: the branch menu stays, its star on")
    func favourite() throws {
        let branches = Branches(in: window)
        let menu = branches.menu
        try row("feature/x", of: menu).onPick?(false)
        let actions = try #require(branches.children.last)
        try row("Add to favourites", of: actions).onPick?(false)
        #expect(branches.starred == ["feature/x"])
        #expect(actions.superview == nil && menu.superview != nil)
        let branch = try row("feature/x", of: menu)
        let icon = try #require(branch.subviews.compactMap { $0 as? IconView }.first)
        #expect(icon.icon == .star && icon.color == Theme.Color.accentText)
    }

    @Test("Resting on a branch opens nothing and moves nothing; a click on another branch moves the actions")
    func clickOnly() throws {
        let branches = Branches(in: window)
        let menu = branches.menu
        menu.hoverRested(onRow: 0)
        #expect(branches.children.isEmpty)
        try row("main", of: menu).onPick?(false)
        let first = try #require(branches.children.last)
        menu.hoverRested(onRow: 1)
        #expect(branches.children.count == 1 && first.superview != nil)
        #expect(try row("main", of: menu).isHighlighted)
        try row("feature/x", of: menu).onPick?(false)
        let second = try #require(branches.children.last)
        #expect(first.superview == nil && second !== first && second.superview != nil)
        #expect(try row("feature/x", of: menu).isHighlighted)
        #expect(type(#selector(NSResponder.cancelOperation(_:)), in: menu))
        #expect(second.superview == nil && menu.superview != nil)
        #expect(type(#selector(NSResponder.cancelOperation(_:)), in: menu))
        #expect(menu.superview == nil)
    }
}
