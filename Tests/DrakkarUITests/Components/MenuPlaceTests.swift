import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Where a menu opens")
struct MenuPlaceTests {
    private func opened(
        rows: Int,
        search: Bool,
        _ placement: PopupMenu.Placement,
        controlTop: CGFloat = 80
    ) throws -> (menu: NSRect, control: NSRect) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        let host = OverlayHost(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = host
        let menu = PopupMenu(
            (0..<rows).map { .item(MenuItem("Row \($0)") {}) },
            width: 260,
            searchPlaceholder: search ? "Search" : nil
        )
        let control = NSRect(x: 100, y: controlTop, width: 90, height: 26)
        menu.show(in: window, anchor: host.convert(control, to: nil), placement: placement)
        defer { menu.close() }
        return (menu.frame, control)
    }

    @Test("A long list scrolls below its control rather than over it")
    func longListBelow() throws {
        let (menu, control) = try opened(rows: 60, search: true, .belowLeading)
        #expect(menu.minY > control.maxY && menu.maxY <= 600)
        let plain = try opened(rows: 60, search: false, .belowTrailing)
        #expect(plain.menu.minY > control.maxY && plain.menu.maxY <= 600)
    }

    @Test("A long list above its control ends over it")
    func longListAbove() throws {
        let (menu, control) = try opened(rows: 60, search: true, .aboveLeading, controlTop: 500)
        #expect(menu.maxY < control.minY && menu.minY >= 0)
    }

    @Test("With little room by the control, and for a menu of actions, every row that fits the window stays in sight")
    func overTheControl() throws {
        let low = try opened(rows: 60, search: true, .belowLeading, controlTop: 500)
        #expect(low.menu.height > 500)
        let actions = try opened(rows: 12, search: false, .belowLeading, controlTop: 300)
        #expect(actions.menu.height > 12 * 28 && actions.menu.maxY <= 600)
    }
}
