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
