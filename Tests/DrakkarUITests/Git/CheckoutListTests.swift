import AppKit
import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// Checkout tag or revision on a small real repository: the search, the keys, clicks and VoiceOver presses
/// on its drawn matches.
@MainActor
@Suite("Checkout tag or revision matches")
struct CheckoutListTests {
    /// The dialog in a window, its field and the list of matches.
    private struct Shown {
        let project: BenchProject
        let store: CheckoutStore
        let window: NSWindow
        let field: NSTextField
        let list: DrawnList
        var checkouts: () -> Int

        func type(_ text: String) async {
            field.stringValue = text
            let change = Notification(name: NSControl.textDidChangeNotification, object: field)
            field.delegate?.controlTextDidChange?(change)
            await settle()
        }

        func command(_ selector: Selector) async {
            _ = field.delegate?.control?(field, textView: NSTextView(), doCommandBy: selector)
            await settle()
        }

        func settle() async {
            await Bench.drain()
            Bench.settle(window)
        }

        /// The view that draws the matches and holds their elements to VoiceOver.
        var canvas: NSView? {
            list.subviews.first.flatMap { ($0 as? NSScrollView)?.documentView?.subviews.last }
        }
    }

    private func show() async throws -> Shown {
        let project = try BenchProject(name: "shop")
        try await project.fill(commits: 12, local: 3, remote: 2, tags: 2)
        let store = CheckoutStore(project: project.store, details: project.git)
        await store.load()
        try #require(store.error == nil)
        var checkouts = 0
        let (dialog, focus) = CheckoutDialog.make(store: store, onCheckout: { checkouts += 1 }, onCancel: {})
        let window = Bench.window(with: dialog, size: NSSize(width: 600, height: 640))
        let field = try #require(focus as? NSTextField)
        let list = try #require(Self.find(DrawnList.self, in: dialog))
        let shown = Shown(
            project: project,
            store: store,
            window: window,
            field: field,
            list: list,
            checkouts: { checkouts }
        )
        await shown.settle()
        return shown
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = find(type, in: child) { return match }
        }
        return nil
    }

    private func rowsOf(_ shown: Shown) -> [NSAccessibilityElement] {
        elementsOf(shown).filter { $0.accessibilityRole() == .button }
    }

    private func elementsOf(_ shown: Shown) -> [NSAccessibilityElement] {
        (shown.canvas?.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
    }

    @Test("The group labels read as text; a match reads its subject and kind after its name")
    func spokenText() async throws {
        let shown = try await show()
        defer { shown.project.remove() }
        await shown.type("order-1")
        let elements = elementsOf(shown)
        #expect(elements.map { $0.accessibilityRole() } == [.staticText, .button])
        #expect(elements.first?.accessibilityLabel() == "BRANCHES")
        let value = elements.last?.accessibilityValue() as? String
        #expect(value?.hasSuffix(" · local") == true)
        #expect(value?.hasPrefix("Fix the order total") == true)
    }

    @Test("A row that is off reads as off, says why, takes no press or click and shows no hand")
    func offRow() throws {
        let list = DrawnList(label: "Rows")
        list.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        let window = Bench.window(with: list, size: list.frame.size)
        var picks: [String] = []
        list.onPick = { id, _ in picks.append(id) }
        list.drawItem = { _, _, _, _ in }
        let why = "Checked out in a workspace; open its tab instead"
        list.show(
            [
                .row("free", height: 28, label: "main"),
                .row("held", height: 28, label: "fix", toolTip: why, isEnabled: false),
            ],
            selectedID: "free"
        )
        Bench.settle(window)
        let canvas = try #require(list.subviews.first.flatMap { ($0 as? NSScrollView)?.documentView?.subviews.last })
        let rows = (canvas.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
        #expect(rows.map { $0.isAccessibilityEnabled() } == [true, false])
        #expect(rows.last?.accessibilityHelp() == why)
        #expect(rows.last?.accessibilityPerformPress() == false)
        let owner = try #require(canvas as? NSViewToolTipOwner)
        let tip = owner.view(canvas, stringForToolTip: 0, point: NSPoint(x: 20, y: 40), userData: nil)
        #expect(tip == why)
        #expect(owner.view(canvas, stringForToolTip: 0, point: NSPoint(x: 20, y: 10), userData: nil).isEmpty)
        let point = canvas.convert(NSPoint(x: 20, y: 40), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type,
                    location: point,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1
                )
            )
            if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
        }
        #expect(picks.isEmpty)
        withExtendedLifetime(window) {}
    }

    @Test("Typing filters the matches; each match is a button named by its tag, branch or short hash")
    func filter() async throws {
        let shown = try await show()
        defer { shown.project.remove() }
        await shown.type("order-1")
        let rows = rowsOf(shown)
        #expect(rows.map { $0.accessibilityLabel() } == ["feature/order-1-coupon"])
        #expect(rows.map { $0.accessibilityRole() } == [.button])
        #expect(rows.first?.isAccessibilitySelected() == true)
        await shown.type("v1.")
        #expect(Set(rowsOf(shown).compactMap { $0.accessibilityLabel() }) == ["v1.0.0", "v1.1.0"])
        await shown.type("no such thing")
        #expect(rowsOf(shown).isEmpty)
        #expect(shown.store.selected == nil)
    }

    @Test("↓ and ↑ move the selection over the matches and keep the same row elements")
    func arrows() async throws {
        let shown = try await show()
        defer { shown.project.remove() }
        await shown.type("feature/order")
        let before = rowsOf(shown)
        #expect(before.count == 3)
        await shown.command(#selector(NSResponder.moveDown(_:)))
        #expect(shown.store.selected?.name == "feature/order-1-coupon")
        let after = rowsOf(shown)
        #expect(zip(before, after).allSatisfy { $0 === $1 })
        #expect(after.map { $0.isAccessibilitySelected() } == [false, true, false])
        await shown.command(#selector(NSResponder.moveDown(_:)))
        await shown.command(#selector(NSResponder.moveDown(_:)))
        #expect(shown.store.selected?.name == "feature/order-2-coupon")
        await shown.command(#selector(NSResponder.moveUp(_:)))
        await shown.command(#selector(NSResponder.moveUp(_:)))
        await shown.command(#selector(NSResponder.moveUp(_:)))
        #expect(shown.store.selected?.name == "feature/order-0-coupon")
    }

    @Test("Return checks out the selected match")
    func returnKey() async throws {
        let shown = try await show()
        defer { shown.project.remove() }
        await shown.command(#selector(NSResponder.insertNewline(_:)))
        #expect(shown.checkouts() == 1)
    }

    @Test("A click on a match selects it and leaves the keyboard in the field; a press does the same")
    func click() async throws {
        let shown = try await show()
        defer { shown.project.remove() }
        shown.window.makeFirstResponder(shown.field)
        let responder = shown.window.firstResponder
        await shown.type("feature/order")
        let target = try #require(shown.store.available.last)
        let rect = try #require(shown.list.rect(of: target.id))
        let point = shown.list.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let hit = try #require(shown.window.contentView?.hitTest(point))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type,
                    location: point,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: shown.window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1
                )
            )
            if type == .leftMouseDown { hit.mouseDown(with: event) } else { hit.mouseUp(with: event) }
        }
        await shown.settle()
        #expect(shown.store.selectedID == target.id)
        #expect(shown.window.firstResponder === responder)
        let first = try #require(rowsOf(shown).first)
        #expect(first.accessibilityPerformPress())
        await shown.settle()
        #expect(shown.store.selectedID == shown.store.available.first?.id)
    }

    @Test("Another selection redraws only the rows it leaves and enters")
    func redrawsTwoRows() throws {
        let list = DrawnList(label: "Rows")
        list.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        let window = Bench.window(with: list, size: list.frame.size)
        var drawn: [Int] = []
        list.drawItem = { index, _, _, _ in drawn.append(index) }
        let items =
            [DrawnListItem.heading("ROWS", height: 26)]
            + (0..<8).map { DrawnListItem.row("r\($0)", height: 28, label: "Row \($0)") }
        list.show(items, selectedID: "r0")
        Bench.settle(window)
        #expect(Set(drawn) == Set(0...8))
        drawn = []
        list.show(items, selectedID: "r1")
        Bench.settle(window)
        #expect(Set(drawn) == [1, 2])
        drawn = []
        list.show(items, selectedID: "r1", redraw: true)
        Bench.settle(window)
        #expect(Set(drawn) == Set(0...8))
        withExtendedLifetime(window) {}
    }

    @Test("The typed text is marked where it first appears, whatever its case")
    func marks() {
        let text = CheckoutText.marked(
            "Feature/feature",
            needle: "feat",
            font: Typography.row,
            color: Theme.Color.textBody
        )
        var marked: [NSRange] = []
        text.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil { marked.append(range) }
        }
        #expect(marked == [NSRange(location: 0, length: 4)])
        let plain = CheckoutText.marked("main", needle: "", font: Typography.row, color: Theme.Color.textBody)
        var hasFill = false
        plain.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: plain.length)) { value, _, _ in
            if value != nil { hasFill = true }
        }
        #expect(!hasFill)
    }
}
