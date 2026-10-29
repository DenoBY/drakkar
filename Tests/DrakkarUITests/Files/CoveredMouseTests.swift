import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Editor, diff and transcript under a dialog or a floating control")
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

    @Test("The code's clip view sets no I-beam of its own, also after the text turns selectable again")
    func clipViewHasNoCursor() throws {
        let content = try #require(window.contentView)
        let scroll = ChromeScrollView(frame: content.bounds)
        scroll.contentView = CodeClipView()
        let editor = CodeTextView.make()
        scroll.documentView = editor
        content.addSubview(scroll)
        editor.isSelectable = false
        editor.isSelectable = true
        #expect(scroll.documentCursor == nil)
        #expect(scroll.contentView.documentCursor == nil)
    }

    @Test("Over the bare editor a move sets the I-beam")
    func bare() throws {
        let editor = try editor()
        #expect(try cursorAfterMove(over: editor, to: NSPoint(x: 300, y: 200)) == NSCursor.iBeam)
    }

    @Test("Over a diagnostic a move sets the I-beam and shows its message")
    func overMark() throws {
        let editor = try editor()
        // The editor pane keeps the view at least the size of what it shows.
        editor.minSize = editor.frame.size
        let word = NSRange(location: 4, length: 6)
        editor.marks = [
            CodeMark(range: word, squiggle: nil, isUnnecessary: true, isDeprecated: false, message: "Unused")
        ]
        let glyphs = try #require(editor.rects(for: word).first)
        let point = editor.convert(NSPoint(x: glyphs.midX, y: glyphs.midY), to: nil)
        #expect(try cursorAfterMove(over: editor, to: point) == NSCursor.iBeam)
        #expect(editor.toolTip == "Unused")
        #expect(try cursorAfterMove(over: editor, to: NSPoint(x: 300, y: 200)) == NSCursor.iBeam)
        #expect(editor.toolTip == nil)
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

    @Test("Over a control floating on the editor a move keeps its pointing hand")
    func underFloatingControl() throws {
        let editor = try editor()
        let control = Surface()
        control.showsPointingHand = true
        control.frame = NSRect(x: 100, y: 10, width: 60, height: 30)
        try #require(window.contentView).addSubview(control)
        NSCursor.pointingHand.set()
        editor.mouseMoved(with: try moved(to: NSPoint(x: 130, y: 375)))
        #expect(NSCursor.current == NSCursor.pointingHand)
    }

    @Test("A cursor update over a control floating on the editor keeps its pointing hand")
    func cursorUpdateUnderFloatingControl() throws {
        let editor = try editor()
        let control = Surface()
        control.showsPointingHand = true
        control.frame = NSRect(x: 100, y: 10, width: 60, height: 30)
        try #require(window.contentView).addSubview(control)
        let update = try #require(
            NSEvent.enterExitEvent(
                with: .cursorUpdate,
                location: NSPoint(x: 130, y: 375),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                trackingNumber: 0,
                userData: nil
            )
        )
        NSCursor.pointingHand.set()
        editor.cursorUpdate(with: update)
        #expect(NSCursor.current == NSCursor.pointingHand)
    }

    @Test("Over a dialog a move in a transcript leaves the cursor alone")
    func transcriptUnderDialog() throws {
        let content = try #require(window.contentView)
        let document = TranscriptDocument(builder: TranscriptBlockBuilder())
        let canvas = TranscriptCanvas(document: document, style: TranscriptStyle())
        canvas.frame = content.bounds
        content.addSubview(canvas)
        NSCursor.arrow.set()
        canvas.mouseMoved(with: try moved(to: NSPoint(x: 300, y: 200)))
        #expect(NSCursor.current == NSCursor.iBeam)
        let host = try #require(OverlayHost.of(window))
        let dialog = NSView(frame: NSRect(x: 200, y: 150, width: 200, height: 100))
        host.present(dialog, scrim: true, dismissOnOutsideClick: nil)
        NSCursor.arrow.set()
        canvas.mouseMoved(with: try moved(to: NSPoint(x: 300, y: 200)))
        #expect(NSCursor.current == NSCursor.arrow)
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
