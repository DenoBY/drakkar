import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Editor and diff under a dialog")
struct CoveredMouseTests {
    private let window: NSWindow = {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = FlippedView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        return window
    }()

    private func editor() throws -> CodeTextView {
        let content = try #require(window.contentView)
        let editor = CodeTextView.make()
        editor.frame = content.bounds
        editor.string = "let answer = 42\nlet question = answer\n"
        content.addSubview(editor)
        return editor
    }

    private func moved(to point: NSPoint) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: .mouseMoved,
                location: point,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 0,
                pressure: 0
            )
        )
    }

    private func cursorAfterMove(over editor: CodeTextView, to point: NSPoint) throws -> NSCursor {
        NSCursor.arrow.set()
        editor.mouseMoved(with: try moved(to: point))
        return NSCursor.current
    }

    @Test("Over the bare editor a move sets the I-beam")
    func bare() throws {
        let editor = try editor()
        #expect(try cursorAfterMove(over: editor, to: NSPoint(x: 300, y: 200)) == NSCursor.iBeam)
    }

    @Test("Over a dialog and its scrim a move leaves the cursor alone")
    func underDialog() throws {
        let editor = try editor()
        let host = try #require(OverlayHost.of(window))
        let dialog = NSView(frame: NSRect(x: 200, y: 150, width: 200, height: 100))
        host.present(dialog, scrim: true, dismissOnOutsideClick: nil)
        #expect(try cursorAfterMove(over: editor, to: NSPoint(x: 300, y: 200)) != NSCursor.iBeam)
        #expect(try cursorAfterMove(over: editor, to: NSPoint(x: 50, y: 50)) != NSCursor.iBeam)
    }

    @Test("A move in a diff under a dialog reaches it as the mouse leaving")
    func diffUnderDialog() throws {
        let content = try #require(window.contentView)
        let diff = DiffContentView(metrics: DiffMetrics())
        diff.frame = content.bounds
        content.addSubview(diff)
        var kinds: [DiffContentView.Mouse] = []
        diff.onMouse = { kind, _ in kinds.append(kind) }
        diff.mouseMoved(with: try moved(to: NSPoint(x: 300, y: 200)))
        let host = try #require(OverlayHost.of(window))
        let dialog = NSView(frame: NSRect(x: 200, y: 150, width: 200, height: 100))
        host.present(dialog, scrim: true, dismissOnOutsideClick: nil)
        diff.mouseMoved(with: try moved(to: NSPoint(x: 300, y: 200)))
        #expect(kinds == [.moved, .exited])
    }
}
