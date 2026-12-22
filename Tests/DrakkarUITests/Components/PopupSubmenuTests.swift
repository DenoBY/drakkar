import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Menu with a submenu")
struct PopupSubmenuTests {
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

    @Test("Move to group opens beside its menu, which stays; Esc and ← close only the submenu; a pick closes both")
    func cascade() throws {
        var picked: [String] = []
        var children: [PopupMenu] = []
        var move = MenuItem("Move to group")
        move.submenu = {
            let child = PopupMenu([.item(MenuItem("Work") { picked.append("Work") })], width: 190)
            children.append(child)
            return child
        }
        let parent = PopupMenu([.item(move), .item(MenuItem("Rename…") { picked.append("Rename") })], width: 210)
        parent.show(in: window, anchor: nil, placement: .at(NSPoint(x: 600, y: 200)))
        parent.keyDown(with: try key(125))
        parent.keyDown(with: try key(124))
        let first = try #require(children.last)
        #expect(first.superview != nil && parent.superview != nil)
        #expect(try onScreen(first).maxX <= onScreen(parent).minX)
        parent.keyDown(with: try key(53, "\u{1b}"))
        #expect(first.superview == nil && parent.superview != nil)
        parent.keyDown(with: try key(36, "\r"))
        let second = try #require(children.last)
        #expect(second !== first && second.superview != nil)
        parent.keyDown(with: try key(123))
        #expect(second.superview == nil && parent.superview != nil)
        parent.keyDown(with: try key(36, "\r"))
        let third = try #require(children.last)
        parent.keyDown(with: try key(36, "\r"))
        #expect(picked == ["Work"])
        #expect(third.superview == nil && parent.superview == nil)
    }

    @Test("Resting on Move to group opens its submenu; resting on another row closes it, on its own row keeps it")
    func hover() throws {
        var children: [PopupMenu] = []
        var move = MenuItem("Move to group")
        move.submenu = {
            let child = PopupMenu([.item(MenuItem("Work"))], width: 190)
            children.append(child)
            return child
        }
        var other = MenuItem("Also with a submenu")
        other.submenu = {
            let child = PopupMenu([.item(MenuItem("Other"))], width: 190)
            children.append(child)
            return child
        }
        let parent = PopupMenu([.item(move), .item(MenuItem("Rename…")), .item(other)], width: 210)
        parent.show(in: window, anchor: nil, placement: .at(NSPoint(x: 600, y: 200)))
        parent.hoverRested(onRow: 0)
        let first = try #require(children.last)
        #expect(first.superview != nil && parent.superview != nil)
        #expect(try onScreen(first).maxX <= onScreen(parent).minX)
        parent.hoverRested(onRow: 0)
        #expect(children.count == 1 && first.superview != nil)
        parent.hoverRested(onRow: 1)
        #expect(first.superview == nil && parent.superview != nil)
        parent.hoverRested(onRow: 0)
        let second = try #require(children.last)
        #expect(second !== first && second.superview != nil)
        parent.hoverRested(onRow: 2)
        let third = try #require(children.last)
        #expect(second.superview == nil && third !== second && third.superview != nil)
        parent.close()
        #expect(third.superview == nil && parent.superview == nil)
    }

    @Test("Without hover, resting opens no submenu and leaves an open one with its row highlighted; a click opens")
    func clickOnly() throws {
        var children: [PopupMenu] = []
        var move = MenuItem("Move to group")
        move.submenu = {
            let child = PopupMenu([.item(MenuItem("Work"))], width: 190)
            children.append(child)
            return child
        }
        let parent = PopupMenu([.item(move), .item(MenuItem("Rename…"))], width: 210)
        parent.opensSubmenusOnHover = false
        parent.show(in: window, anchor: nil, placement: .at(NSPoint(x: 600, y: 200)))
        parent.hoverRested(onRow: 0)
        #expect(children.isEmpty)
        try #require(rows(in: parent).first { $0.item.title == "Move to group" }).onPick?(false)
        let child = try #require(children.last)
        parent.hoverRested(onRow: 1)
        #expect(child.superview != nil && parent.superview != nil)
        #expect(try #require(rows(in: parent).first { $0.item.title == "Move to group" }).isHighlighted)
    }

    @Test(
        "Refreshed while open, a menu shows the new rows, its folds and a new group's, and its open submenu, refreshed"
    )
    func refresh() throws {
        var children: [PopupMenu] = []
        func entries(_ branch: String) -> [MenuEntry] {
            var project = MenuItem("api")
            project.note = branch
            project.submenu = {
                var current = MenuItem(branch)
                current.isCurrent = true
                let child = PopupMenu([.item(current), .item(MenuItem("Commit…"))], width: 190)
                children.append(child)
                return child
            }
            var local = MenuItem("Local")
            local.nesting.isCollapsible = true
            var nested = MenuItem("feature/x")
            nested.nesting.indent = 12
            guard branch == "main" else { return [.item(project), .item(local), .item(nested)] }
            var remote = MenuItem("Remote")
            remote.nesting.isCollapsible = true
            remote.nesting.isCollapsed = true
            var tracking = MenuItem("origin/main")
            tracking.nesting.indent = 12
            return [.item(project), .item(local), .item(nested), .item(remote), .item(tracking)]
        }
        let parent = PopupMenu(entries("feature/x"), width: 210)
        parent.show(in: window, anchor: nil, placement: .at(NSPoint(x: 600, y: 200)))
        try #require(rows(in: parent).first { $0.item.title == "Local" }).onPick?(false)
        #expect(!rows(in: parent).contains { $0.item.title == "feature/x" && !$0.isHidden })
        parent.keyDown(with: try key(125))
        parent.keyDown(with: try key(124))
        let child = try #require(children.last)

        parent.refresh(entries("main"))

        #expect(rows(in: parent).map(\.item.title) == ["api", "Local", "Remote"])
        let project = try #require(rows(in: parent).first)
        #expect(project.item.note == "main")
        #expect(project.isHighlighted)
        #expect(child.superview != nil)
        #expect(rows(in: child).map(\.item.title) == ["main", "Commit…"])
        parent.close()
        #expect(child.superview == nil && parent.superview == nil)
    }

    /// The middle of the row titled `title`, in window coordinates.
    private func point(onRow title: String, of menu: PopupMenu) throws -> NSPoint {
        let row = try #require(rows(in: menu).first { $0.item.title == title })
        return row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
    }

    private func rows(in view: NSView) -> [MenuRowView] {
        view.subviews.flatMap { ($0 as? MenuRowView).map { [$0] } ?? rows(in: $0) }
    }

    /// A parent menu with its Move to group submenu open.
    private struct Opened {
        let parent: PopupMenu
        let child: PopupMenu
        /// What Rename… ran: "Rename", or "⇧Rename" for its ⇧ action.
        let picked: () -> [String]
    }

    private func openMoveToGroup() throws -> Opened {
        var picked: [String] = []
        var children: [PopupMenu] = []
        var move = MenuItem("Move to group")
        move.submenu = {
            let child = PopupMenu([.item(MenuItem("Work"))], width: 190)
            children.append(child)
            return child
        }
        var rename = MenuItem("Rename…") { picked.append("Rename") }
        rename.shiftAction = { picked.append("⇧Rename") }
        let parent = PopupMenu([.item(move), .item(rename)], width: 210)
        parent.show(in: window, anchor: nil, placement: .at(NSPoint(x: 600, y: 200)))
        parent.hoverRested(onRow: 0)
        window.contentView?.layoutSubtreeIfNeeded()
        return Opened(parent: parent, child: try #require(children.last)) { picked }
    }

    /// The frame of `menu` on screen.
    private func onScreen(_ menu: PopupMenu) throws -> NSRect {
        let window = try #require(menu.window)
        return window.convertToScreen(menu.convert(menu.bounds, to: nil))
    }

    @Test("The submenu has a child window of its own, never key and without the system's rimmed shadow")
    func childWindow() throws {
        let opened = try openMoveToGroup()
        let panel = try #require(opened.child.window as? SubmenuPanel)
        #expect(panel !== window && panel.parent === window && !panel.canBecomeKey && !panel.hasShadow)
        #expect(window.childWindows?.contains(panel) == true)
        opened.parent.close()
        #expect(opened.child.superview == nil && window.childWindows?.contains(panel) != true)
    }

    @Test("Its shadow-menu falls in a window under it that the mouse goes through, and goes with it")
    func childShadow() throws {
        let opened = try openMoveToGroup()
        let panel = try #require(opened.child.window as? SubmenuPanel)
        let shadow = panel.shadowPanel
        let room = MenuShadowPanel.room
        #expect(shadow.parent === window && shadow.ignoresMouseEvents && !shadow.hasShadow && !shadow.canBecomeKey)
        #expect(shadow.frame.minX + room.left == panel.frame.minX && shadow.frame.maxX - room.right == panel.frame.maxX)
        #expect(shadow.frame.minY + room.bottom == panel.frame.minY && shadow.frame.maxY - room.top == panel.frame.maxY)
        let caster = try #require(shadow.contentView?.subviews.first as? Surface)
        #expect(caster.dropShadow == DesignTokens.Shadow.menu && opened.child.dropShadow == nil)
        opened.parent.close()
        #expect(window.childWindows?.contains(shadow) != true && !shadow.isVisible)
    }

    @Test("Folding a group closes the open submenu, whose row moves; the menu stays")
    func foldCloses() throws {
        var children: [PopupMenu] = []
        var group = MenuItem("Local")
        group.nesting.isCollapsible = true
        var branch = MenuItem("main")
        branch.nesting.indent = 8
        branch.submenu = {
            let child = PopupMenu([.item(MenuItem("Checkout"))], width: 190)
            children.append(child)
            return child
        }
        let parent = PopupMenu([.item(group), .item(branch)], width: 210)
        parent.show(in: window, anchor: nil, placement: .at(NSPoint(x: 300, y: 200)))
        parent.hoverRested(onRow: 1)
        let child = try #require(children.last)
        try #require(rows(in: parent).first { $0.item.title == "Local" }).onPick?(false)
        #expect(child.superview == nil && parent.superview != nil)
    }

    @Test("The window resizing under an open submenu closes both menus")
    func resizeCloses() throws {
        let opened = try openMoveToGroup()
        window.setContentSize(NSSize(width: 880, height: 600))
        #expect(opened.child.superview == nil && opened.parent.superview == nil)
    }

    @Test("With the submenu open, a click on another row picks it, ⇧ included, and closes both")
    func pickWhileOpen() throws {
        let shifted = try openMoveToGroup()
        try #require(rows(in: shifted.parent).first { $0.item.title == "Rename…" }).onPick?(true)
        #expect(shifted.picked() == ["⇧Rename"] && shifted.parent.superview == nil && shifted.child.superview == nil)
        let plain = try openMoveToGroup()
        try #require(rows(in: plain.parent).first { $0.item.title == "Rename…" }).onPick?(false)
        #expect(plain.picked() == ["Rename"] && plain.parent.superview == nil)
    }

    @Test("The pointer rests on a row only when it is over that row")
    func pointerRest() throws {
        let parent = try openMoveToGroup().parent
        let move = try #require(rows(in: parent).first { $0.item.title == "Move to group" })
        #expect(parent.isPointer(atWindowPoint: try point(onRow: "Move to group", of: parent), on: move))
        #expect(!parent.isPointer(atWindowPoint: try point(onRow: "Rename…", of: parent), on: move))
        #expect(!parent.isPointer(atWindowPoint: parent.convert(NSPoint(x: 2, y: 2), to: nil), on: move))
    }

    @Test("A click on Move to group with its submenu open keeps it, so a slow click after the rest cannot close it")
    func clickAfterRest() throws {
        let opened = try openMoveToGroup()
        let move = try #require(rows(in: opened.parent).first { $0.item.title == "Move to group" })
        move.onPick?(false)
        #expect(opened.child.superview != nil && opened.parent.superview != nil)
    }
}
