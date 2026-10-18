import AppKit
import Testing

@testable import DrakkarUI

/// Stands in for Open file or Find in files.
private final class Panel: NSView, KeyboardPanel {}

@MainActor
@Suite("A tab just shown and the keyboard")
struct EditorFocusTests {
    @Test("A field inside Open file or Find in files keeps the keyboard, as the tree does; other views give it up")
    func keepsKeyboard() {
        let panel = Panel(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 20))
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 20))
        // The field editor sits inside the field while it is edited.
        field.addSubview(editor)
        panel.addSubview(field)
        #expect(FilesWorkArea.keepsKeyboard(field))
        #expect(FilesWorkArea.keepsKeyboard(editor))
        #expect(FilesWorkArea.keepsKeyboard(NSTableView()))
        #expect(!FilesWorkArea.keepsKeyboard(NSTextView()))
        #expect(!FilesWorkArea.keepsKeyboard(nil))
    }
}
