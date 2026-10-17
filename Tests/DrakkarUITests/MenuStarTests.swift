import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The star of a menu row")
struct MenuStarTests {
    private let window: NSWindow = {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }()

    private final class Counts {
        var isOn = false
        var picks = 0
    }

    private func row(_ counts: Counts, filled: Bool = false) -> MenuRowView {
        var item = MenuItem("feature/x", icon: .branch) { counts.picks += 1 }
        item.star = MenuStar(isOn: { counts.isOn }, isFilled: filled, toggle: { counts.isOn.toggle() })
        let row = MenuRowView(item: item, entryIndex: 0)
        row.frame = NSRect(x: 0, y: 0, width: 300, height: 28)
        row.onPick = { _ in item.action?() }
        window.contentView?.addSubview(row)
        row.layoutSubtreeIfNeeded()
        return row
    }

    private func mouseUp(at x: CGFloat, in row: MenuRowView) throws -> NSEvent {
        let point = row.convert(NSPoint(x: x, y: row.bounds.midY), to: nil)
        return try #require(
            NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: point,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 0
            )
        )
    }

    private func icon(of row: MenuRowView) throws -> IconView {
        try #require(row.subviews.compactMap { $0 as? IconView }.first)
    }

    @Test("A click on the star toggles it and leaves the row unpicked; a click on the name picks")
    func clickTargets() throws {
        let counts = Counts()
        let row = row(counts)
        row.mouseUp(with: try mouseUp(at: 16, in: row))
        #expect(counts.isOn)
        #expect(counts.picks == 0)
        row.mouseUp(with: try mouseUp(at: 120, in: row))
        #expect(counts.picks == 1)
    }

    @Test("The branch icon until the pointer comes; an on star is accent, filled for the current branch")
    func looks() throws {
        let counts = Counts()
        let plain = row(counts)
        #expect(try icon(of: plain).icon == .branch)
        plain.isHighlighted = true
        #expect(try icon(of: plain).icon == .star)
        #expect(try icon(of: plain).color == Theme.Color.textBody)
        counts.isOn = true
        let current = row(counts, filled: true)
        #expect(try icon(of: current).color == Theme.Color.accentText)
        #expect(try icon(of: current).fill == Theme.Color.accentText)
    }
}
