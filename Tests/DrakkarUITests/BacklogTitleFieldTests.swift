import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The title field of a task being edited")
struct BacklogTitleFieldTests {
    @Test("Its border turns accent as it takes the keyboard, before anything is typed, and back as it leaves")
    func accentOnFocus() {
        let window = OffscreenWindow(size: NSSize(width: 400, height: 200))
        let host = FlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        window.contentView = host
        let title = SpellingField(font: BacklogType.titleField)
        title.frame = NSRect(x: 10, y: 10, width: 300, height: 34)
        let other = NSTextField(frame: NSRect(x: 10, y: 60, width: 300, height: 24))
        host.addSubview(title)
        host.addSubview(other)
        #expect(title.border == Theme.Color.borderControl)
        title.focus()
        #expect(title.border == Theme.Color.accent)
        window.makeFirstResponder(other)
        #expect(title.border == Theme.Color.borderControl)
    }
}

@MainActor
@Suite("The text of a task to read and select")
struct SelectableTextTests {
    private func bench(_ text: SelectableText, width: CGFloat = 300) -> NSWindow {
        let window = OffscreenWindow(size: NSSize(width: 400, height: 200))
        let host = FlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        window.contentView = host
        host.addSubview(text)
        text.frame = NSRect(x: 10, y: 10, width: width, height: text.height(forWidth: width))
        return window
    }

    @Test("It is read-only, without background or insets, and its selection takes the selected text's token")
    func look() {
        let text = SelectableText(font: BacklogType.cardTitle, color: Theme.Color.textPrimary)
        #expect(!text.isEditable && text.isSelectable && !text.drawsBackground)
        #expect(text.textContainerInset == .zero && text.textContainer?.lineFragmentPadding == 0)
        let selection = text.selectedTextAttributes[.backgroundColor] as? NSColor
        #expect(selection == Theme.Color.termSelection.nsColor)
        #expect(text.accessibilityRole() == .staticText)
    }

    @Test("Its height grows as the text wraps at a narrower width, and the measure leaves the view's width alone")
    func height() {
        let text = SelectableText(font: BacklogType.cardTitle, color: Theme.Color.textPrimary)
        text.text = "Git log keeps the old branch after checkout in a workspace"
        _ = bench(text, width: 600)
        let line = text.height(forWidth: 600)
        #expect(line > 0)
        #expect(text.height(forWidth: 120) > line)
        #expect(text.textContainer?.size.width == 600)
    }

    @Test("⌘A selects it all; new text it already shows keeps the selection; losing the keyboard takes it off")
    func selection() {
        let text = SelectableText(font: BacklogType.cardTitle, color: Theme.Color.textPrimary)
        text.text = "Show the Todo count"
        let window = bench(text)
        let other = NSTextField(frame: NSRect(x: 10, y: 60, width: 300, height: 24))
        window.contentView?.addSubview(other)
        var focused = 0
        text.onFocus = { focused += 1 }
        window.makeFirstResponder(text)
        #expect(focused == 1)
        text.selectAll(nil)
        #expect(text.selectedRange() == NSRange(location: 0, length: 19))
        text.text = "Show the Todo count"
        #expect(text.selectedRange().length == 19)
        window.makeFirstResponder(other)
        #expect(text.selectedRange().length == 0)
        text.setAccessibilityFocused(true)
        #expect(window.firstResponder === text)
    }

    @Test("Esc goes to its owner, as a key and as cancelOperation")
    func escape() throws {
        let text = SelectableText(font: BacklogType.cardTitle, color: Theme.Color.textPrimary)
        let window = bench(text)
        var escapes = 0
        text.onEscape = { escapes += 1 }
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false,
                keyCode: BacklogKey.escape
            )
        )
        text.keyDown(with: event)
        text.cancelOperation(nil)
        #expect(escapes == 2)
    }

    @Test("Text in several fonts keeps them")
    func keepsFonts() {
        let text = SelectableText(font: BacklogType.rowTitle, color: Theme.Color.textBody)
        let shown = NSMutableAttributedString(string: "#31", attributes: [.font: BacklogType.number])
        shown.append(NSAttributedString(string: " title", attributes: [.font: BacklogType.rowTitle]))
        text.show(shown)
        #expect(text.string == "#31 title")
        #expect(text.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == BacklogType.number)
        #expect(text.textStorage?.attribute(.font, at: 5, effectiveRange: nil) as? NSFont == BacklogType.rowTitle)
    }
}
