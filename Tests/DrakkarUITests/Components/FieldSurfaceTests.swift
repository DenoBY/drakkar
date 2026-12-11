import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The border of a field's box follows the keyboard")
struct FieldSurfaceTests {
    private struct Bench {
        let window: OffscreenWindow
        let other: NSTextField
    }

    private func bench(_ boxes: NSView...) -> Bench {
        let window = OffscreenWindow(size: NSSize(width: 400, height: 300))
        let host = FlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = host
        for (index, box) in boxes.enumerated() {
            box.frame = NSRect(x: 10, y: 10 + CGFloat(index) * 50, width: 300, height: 34)
            host.addSubview(box)
        }
        let other = NSTextField(frame: NSRect(x: 10, y: 250, width: 300, height: 24))
        host.addSubview(other)
        return Bench(window: window, other: other)
    }

    @Test("A field box turns accent as its field takes the keyboard, before anything is typed, and back as it leaves")
    func fieldBox() {
        let box = FieldBox(text: "main")
        let next = FieldBox()
        let shown = bench(box, next)
        #expect(box.border == Theme.Color.borderControl)
        shown.window.makeFirstResponder(box.field)
        #expect(box.border == Theme.Color.accent)
        #expect(next.border == Theme.Color.borderControl)
        shown.window.makeFirstResponder(next.field)
        #expect(box.border == Theme.Color.borderControl)
        #expect(next.border == Theme.Color.accent)
        shown.window.makeFirstResponder(shown.other)
        #expect(next.border == Theme.Color.borderControl)
    }

    @Test("Every kind of field box draws only its own border, no system focus ring", arguments: [false, true])
    func noSystemFocusRing(isLiteral: Bool) {
        let box = FieldBox(text: "prod-logs", isLiteral: isLiteral)
        #expect(box.field.focusRingType == .none)
    }

    @Test("Red wins over the keyboard's accent; showsFocus keeps the accent without the keyboard")
    func overrides() {
        let box = FieldBox()
        let shown = bench(box)
        shown.window.makeFirstResponder(box.field)
        box.isInvalid = true
        #expect(box.border == Theme.Color.statusError)
        box.isInvalid = false
        shown.window.makeFirstResponder(shown.other)
        box.showsFocus = true
        #expect(box.border == Theme.Color.accent)
    }

    @Test("A read-only field with the keyboard keeps the control border")
    func readOnly() {
        let box = FieldBox()
        box.field.isEditable = false
        let shown = bench(box)
        shown.window.makeFirstResponder(box.field)
        #expect(box.border == Theme.Color.borderControl)
    }

    @Test("A box around a text view turns accent while the text view has the keyboard")
    func textView() {
        let box = FieldSurface()
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 34))
        box.addSubview(text)
        box.input = text
        let shown = bench(box)
        #expect(box.border == Theme.Color.borderControl)
        shown.window.makeFirstResponder(text)
        #expect(box.border == Theme.Color.accent)
        shown.window.makeFirstResponder(shown.other)
        #expect(box.border == Theme.Color.borderControl)
    }

    @Test("The search box lights up the same way")
    func searchBox() {
        let box = SearchBox(placeholder: "Branch", font: Typography.row, iconSize: 12, padding: 8)
        let shown = bench(box)
        shown.window.makeFirstResponder(box.field)
        #expect(box.border == Theme.Color.accent)
        shown.window.makeFirstResponder(shown.other)
        #expect(box.border == Theme.Color.borderControl)
    }
}
