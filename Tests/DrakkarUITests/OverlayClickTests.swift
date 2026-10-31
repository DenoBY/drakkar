import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Clicks on and around a menu shown in the overlay")
struct OverlayClickTests {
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

    /// Presents a panel that handles no clicks itself, as Open file and Find in files do on their empty
    /// spots, and counts the outside clicks that close it.
    private func presentPanel() throws -> (panel: Surface, closes: () -> Int) {
        let host = try #require(OverlayHost.of(window))
        let panel = Surface(background: Theme.Color.surfaceChrome)
        panel.frame = NSRect(x: 150, y: 100, width: 300, height: 200)
        var closes = 0
        host.present(panel, scrim: false, dismissOnOutsideClick: { closes += 1 })
        return (panel, { closes })
    }

    /// Delivers a press at `point` of the window to the view the window finds there, as a click does.
    private func click(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSView {
        let content = try #require(window.contentView)
        let frame = try #require(content.superview)
        let view = try #require(content.hitTest(frame.convert(point, from: nil)))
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
        if type == .rightMouseDown { view.rightMouseDown(with: event) } else { view.mouseDown(with: event) }
        return view
    }

    @Test("A click or right click on an empty spot of the panel keeps it open")
    func insideKeepsOpen() throws {
        let (panel, closes) = try presentPanel()
        // The panel's middle, in window coordinates: the content view is flipped, the window is not.
        let inside = NSPoint(x: 300, y: 200)
        #expect(try click(.leftMouseDown, at: inside) === panel)
        _ = try click(.rightMouseDown, at: inside)
        #expect(closes() == 0)
    }

    @Test("A panel's footer closes it on Esc close, not on the empty room after it")
    func footerCloseHint() throws {
        let footer = PanelFooter()
        footer.frame = NSRect(x: 0, y: 368, width: 600, height: 32)
        try #require(window.contentView).addSubview(footer)
        footer.show(hints: [KeyHint("Esc", "close")], trailing: "")
        footer.layoutSubtreeIfNeeded()
        var closes = 0
        footer.onClose = { closes += 1 }
        // The footer sits at the bottom of the flipped content view, the window's y runs up.
        _ = try click(.leftMouseDown, at: NSPoint(x: 400, y: 16))
        #expect(closes == 0)
        _ = try click(.leftMouseDown, at: NSPoint(x: FilesMetrics.panelInset + 6, y: 16))
        #expect(closes == 1)
    }

    @Test("The key hints by a name edited in place act on a click: ↵ rename commits, Esc cancel cancels")
    func editHintClicks() throws {
        var pressed: [String] = []
        let hints = EditKeyHints(
            action: "rename",
            onCommit: { pressed.append("commit") },
            onCancel: { pressed.append("cancel") }
        )
        hints.frame = NSRect(x: 0, y: 384, width: hints.fittingWidth, height: 16)
        try #require(window.contentView).addSubview(hints)
        hints.layoutSubtreeIfNeeded()
        // The hints sit at the bottom of the flipped content view, the window's y runs up.
        _ = try click(.leftMouseDown, at: NSPoint(x: 4, y: 8))
        _ = try click(.leftMouseDown, at: NSPoint(x: hints.fittingWidth - 12, y: 8))
        _ = try click(.leftMouseDown, at: NSPoint(x: hints.fittingWidth + 40, y: 8))
        #expect(pressed == ["commit", "cancel"])
    }

    @Test("A click or right click outside the panel closes it")
    func outsideCloses() throws {
        let (panel, closes) = try presentPanel()
        let outside = NSPoint(x: 40, y: 40)
        #expect(try click(.leftMouseDown, at: outside) !== panel)
        _ = try click(.rightMouseDown, at: outside)
        #expect(closes() == 2)
    }
}
