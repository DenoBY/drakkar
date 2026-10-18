import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Adjacent lit rows of a menu")
struct MenuLitRowsTests {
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

    private func down() throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: 125
            )
        )
    }

    private static func subtree(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(subtree)
    }

    private static func item(_ title: String, selected: Bool = false) -> MenuEntry {
        var item = MenuItem(title) {}
        item.isSelected = selected
        return .item(item)
    }

    private func show(_ entries: [MenuEntry]) -> PopupMenu {
        let menu = PopupMenu(entries, width: 260)
        menu.show(in: window, anchor: nil, placement: .at(NSPoint(x: 100, y: 100)))
        return menu
    }

    /// The rounded corners of each row by title: `all`, `top`, `bottom` or `none`.
    private static func corners(_ menu: PopupMenu) -> [String: String] {
        var result: [String: String] = [:]
        for row in subtree(menu).compactMap({ $0 as? MenuRowView }) {
            result[row.item.title] =
                switch row.roundedCorners {
                case .all: "all"
                case .top: "top"
                case .bottom: "bottom"
                case []: "none"
                default: "\(row.roundedCorners)"
                }
        }
        return result
    }

    @Test("A lit row and the highlighted one under it make one shape; a divider or a header keeps rows apart")
    func joins() throws {
        let menu = show([
            Self.item("main", selected: true), Self.item("x"), Self.item("y"),
            .divider, Self.item("z", selected: true),
            .header("Other"), Self.item("w"),
        ])
        let apart = ["main": "all", "x": "all", "y": "all", "z": "all", "w": "all"]
        #expect(Self.corners(menu) == apart)
        menu.keyDown(with: try down())
        menu.keyDown(with: try down())
        #expect(Self.corners(menu) == ["main": "top", "x": "bottom", "y": "all", "z": "all", "w": "all"])
        menu.keyDown(with: try down())
        #expect(Self.corners(menu) == apart)
        menu.keyDown(with: try down())
        menu.keyDown(with: try down())
        #expect(Self.corners(menu) == apart)
    }

    @Test("Three lit rows in a row: the middle one is square at both ends")
    func middle() throws {
        let menu = show([Self.item("a", selected: true), Self.item("b"), Self.item("c", selected: true)])
        menu.keyDown(with: try down())
        menu.keyDown(with: try down())
        #expect(Self.corners(menu) == ["a": "top", "b": "none", "c": "bottom"])
    }
}
