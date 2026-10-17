import AppKit
import DrakkarTerminal
import Testing

private final class FlippedContent: NSView {
    override var isFlipped: Bool { true }
}

@Test("A click finds the pane under it in a flipped content view, the top one at the top")
func hitTestInFlippedContent() {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 400),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    let content = FlippedContent()
    window.contentView = content
    let top = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
    let bottom = NSView(frame: NSRect(x: 0, y: 300, width: 400, height: 100))
    content.addSubview(top)
    content.addSubview(bottom)
    let nearTop = top.convert(NSPoint(x: 200, y: 50), to: nil)
    let nearBottom = bottom.convert(NSPoint(x: 200, y: 50), to: nil)
    #expect(TerminalView.view(at: nearTop, in: window) === top)
    #expect(TerminalView.view(at: nearBottom, in: window) === bottom)
}
