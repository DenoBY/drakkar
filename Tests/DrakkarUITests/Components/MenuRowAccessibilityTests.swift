import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Menu rows to VoiceOver")
struct MenuRowAccessibilityTests {
    private let window: NSWindow = {
        let window = OffscreenWindow(size: NSSize(width: 900, height: 600))
        return window
    }()

    private func rows(_ entries: [MenuEntry]) -> [MenuRowView] {
        let menu = PopupMenu(entries, width: 260)
        menu.show(in: window, anchor: nil, placement: .at(NSPoint(x: 100, y: 100)))
        return Self.subtree(menu).compactMap { $0 as? MenuRowView }
    }

    private static func subtree(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(subtree)
    }

    @Test("A row is a menu item named by its title, enabled as the item is")
    func roleAndLabel() throws {
        var gone = MenuItem("Gone") {}
        gone.isEnabled = false
        let found = rows([.item(MenuItem("Open") {}), .item(gone)])
        let open = try #require(found.first { $0.item.title == "Open" })
        let disabled = try #require(found.first { $0.item.title == "Gone" })
        #expect(open.isAccessibilityElement())
        #expect(open.accessibilityRole() == .menuItem)
        #expect(open.accessibilityLabel() == "Open")
        #expect(open.isAccessibilityEnabled())
        #expect(!disabled.isAccessibilityEnabled())
    }

    @Test("The current row of a list, such as the active tab in ▾, reads as selected; the others do not")
    func current() throws {
        var active = MenuItem("notes") {}
        active.isCurrent = true
        let found = rows([.item(MenuItem("main") {}), .item(active)])
        let current = try #require(found.first { $0.item.title == "notes" })
        let other = try #require(found.first { $0.item.title == "main" })
        #expect(current.isAccessibilitySelected())
        #expect(!other.isAccessibilitySelected())
    }

    @Test("A ticked row reads as selected; one with its ✓ room empty does not")
    func ticked() throws {
        var on = MenuItem("Shop") {}
        on.tick = true
        var off = MenuItem("drakkar") {}
        off.tick = false
        let found = rows([.item(on), .item(off)])
        #expect(try #require(found.first { $0.item.title == "Shop" }).isAccessibilitySelected())
        #expect(try !#require(found.first { $0.item.title == "drakkar" }).isAccessibilitySelected())
    }

    @Test("Pressing an enabled row picks it; a disabled one refuses and runs nothing")
    func press() throws {
        var picked: [String] = []
        var gone = MenuItem("Gone") { picked.append("gone") }
        gone.isEnabled = false
        let first = rows([.item(MenuItem("Open") { picked.append("open") }), .item(gone)])
        let disabled = try #require(first.first { $0.item.title == "Gone" })
        #expect(!disabled.accessibilityPerformPress())
        #expect(picked.isEmpty)
        let open = try #require(rows([.item(MenuItem("Open") { picked.append("open") })]).first)
        #expect(open.accessibilityPerformPress())
        #expect(picked == ["open"])
    }
}
