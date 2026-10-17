import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Tab rename draft")
struct RenameDraftTests {
    private func window(with fields: NSTextField...) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        for field in fields {
            field.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
            window.contentView?.addSubview(field)
        }
        return window
    }

    @Test("What was typed and where the caret was go over to the field that replaces the old one")
    func typedTextSurvives() throws {
        let old = NSTextField(string: "fix-reat")
        let new = NSTextField(string: "fix-reattach")
        let window = window(with: old, new)
        window.makeFirstResponder(old)
        let editor = try #require(old.currentEditor())
        editor.selectedRange = NSRange(location: 8, length: 0)
        let draft = RenameDraft(of: old)
        old.removeFromSuperview()
        draft.restore(into: new)
        #expect(new.stringValue == "fix-reat")
        #expect(new.currentEditor()?.selectedRange == NSRange(location: 8, length: 0))
    }

    @Test("A field left for another view does not take the keyboard back")
    func unfocusedStaysUnfocused() {
        let old = NSTextField(string: "draft")
        let new = NSTextField(string: "name")
        let other = NSTextField(string: "")
        let window = window(with: old, new, other)
        window.makeFirstResponder(other)
        let draft = RenameDraft(of: old)
        draft.restore(into: new)
        #expect(new.stringValue == "draft")
        #expect(new.currentEditor() == nil)
    }

    @Test("A new rename selects the whole name")
    func newRenameSelectsAll() {
        let draft = RenameDraft.selectingAll(of: "ws-1 · ✻")
        #expect(draft.selection == NSRange(location: 0, length: ("ws-1 · ✻" as NSString).length))
    }
}
