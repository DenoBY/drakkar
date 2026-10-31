import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Controls over the Markdown preview")
struct MarkdownPreviewControlsTests {
    private func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await condition()
    }

    /// The page's cursor at a point of the preview, in its pixels from the top left.
    private func cursor(at point: NSPoint, in preview: MarkdownPreviewView) async -> String? {
        await preview.evaluate(
            "const at = document.elementFromPoint(x, y); return at ? getComputedStyle(at).cursor : null",
            ["x": point.x, "y": point.y]
        ) as? String
    }

    @Test("Under a control on top the page shows the pointing hand, beside it the text's own cursor, as it moves")
    func handUnderControl() async {
        let window = OffscreenWindow(size: NSSize(width: 600, height: 400))
        let host = FlippedView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        window.contentView = host
        let preview = MarkdownPreviewView(directory: "") { _ in nil }
        preview.frame = host.bounds
        host.addSubview(preview)
        let control = NSView(frame: NSRect(x: 500, y: 10, width: 80, height: 24))
        host.addSubview(control)
        preview.controlsOnTop = [control]
        let text = String(repeating: "Words under the switch and beside it. ", count: 40)
        preview.show(MarkdownHTML.render(text, at: MarkdownLocation(path: "README.md")), split: false, line: nil)
        preview.layoutSubtreeIfNeeded()
        #expect(await eventually { preview.isLoaded })

        #expect(await eventually { await cursor(at: NSPoint(x: 540, y: 22), in: preview) == "pointer" })
        #expect(await cursor(at: NSPoint(x: 300, y: 22), in: preview) != "pointer")

        control.frame.origin.x = 100
        preview.controlsMoved()
        #expect(await eventually { await cursor(at: NSPoint(x: 140, y: 22), in: preview) == "pointer" })
        #expect(await cursor(at: NSPoint(x: 540, y: 22), in: preview) != "pointer")
        withExtendedLifetime(window) {}
    }

    @Test("Off whole points of the window the web view grows to them, so no strip of its own background shows")
    func webViewOnWholePoints() throws {
        let window = OffscreenWindow(size: NSSize(width: 600, height: 400))
        let host = FlippedView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        window.contentView = host
        let preview = MarkdownPreviewView(directory: "", flush: Theme.Color.surfaceChrome) { _ in nil }
        host.addSubview(preview)
        preview.frame = NSRect(x: 17.23, y: 20.4, width: 466.5, height: 300.3)
        preview.layoutSubtreeIfNeeded()
        let web = try #require(preview.subviews.first)
        let shown = web.convert(web.bounds, to: nil)
        #expect(shown == shown.integral)
        #expect(shown.contains(preview.convert(preview.bounds, to: nil)))
        preview.setFrameOrigin(NSPoint(x: 30.6, y: 12.7))
        preview.layoutSubtreeIfNeeded()
        let moved = web.convert(web.bounds, to: nil)
        #expect(moved == moved.integral)
        #expect(moved.contains(preview.convert(preview.bounds, to: nil)))
    }
}
