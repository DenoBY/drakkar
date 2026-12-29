import AppKit
import DrakkarCore
import DrakkarTestSupport
import Testing
import WebKit

@testable import DrakkarUI

@MainActor
@Suite("A Markdown preview whose graphics process exited")
struct MarkdownPreviewRecoveryTests {
    private let window = OffscreenWindow(size: NSSize(width: 400, height: 200))
    private let preview = MarkdownPreviewView(directory: "") { _ in nil }

    private func showPage(_ text: String) async {
        window.contentView = preview
        preview.show(page(text), split: false, line: nil)
        preview.layoutSubtreeIfNeeded()
        #expect(await eventually { preview.isDrawn })
    }

    private func page(_ text: String) -> MarkdownPage {
        MarkdownHTML.render(text, at: MarkdownLocation(path: "task.md"))
    }

    private func webView() throws -> WKWebView {
        try #require(preview.subviews.compactMap { $0 as? WKWebView }.first)
    }

    private func scrollTop() async -> Double {
        await preview.evaluate("return window.scrollY", [:]) as? Double ?? 0
    }

    @Test("On screen it shows the page again in a new web view, scrolled and focused as it was")
    func replacedOnScreen() async throws {
        await showPage(String(repeating: "A paragraph.\n\n", count: 100))
        #expect(await eventually { preview.graphicsWatch != nil })
        let lost = try webView()
        window.makeFirstResponder(lost)
        preview.scroll(toLine: 101)
        #expect(await eventually { await scrollTop() > 0 })
        let top = await scrollTop()
        #expect(await eventually { preview.subviews.contains { ($0 as? ChromeScroller)?.doubleValue ?? 0 > 0 } })

        preview.graphicsExited()

        let new = try webView()
        #expect(new !== lost)
        #expect(new.frame == lost.frame)
        #expect(await eventually { await abs(scrollTop() - top) < 20 })
        #expect(await preview.findText()?.contains("A paragraph.") == true)
        #expect(window.firstResponder === new)
        #expect(await eventually { preview.graphicsWatch != nil })
    }

    @Test("Hidden it waits, and shows the text it was last given once it is on screen")
    func replacedWhenShown() async throws {
        await showPage("First")
        let lost = try webView()
        preview.isHidden = true
        preview.graphicsExited()
        preview.show(page("Second"), split: false, line: nil)
        #expect(try webView() === lost)

        preview.isHidden = false

        #expect(try webView() !== lost)
        #expect(await eventually { await preview.findText()?.contains("Second") == true })
    }
}
