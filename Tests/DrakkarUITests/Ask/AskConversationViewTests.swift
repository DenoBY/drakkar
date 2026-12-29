import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarTestSupport
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Ask's conversation")
struct AskConversationViewTests {
    nonisolated private static let wideCode = "```sh\n" + String(repeating: "make everything ", count: 40) + "\n```\n"
    nonisolated private static let wideTable =
        "| " + String(repeating: "a_long_name_of_a_column | ", count: 20) + "\n| "
        + String(repeating: "--- | ", count: 20) + "\n| " + String(repeating: "x | ", count: 20) + "\n"

    private let window = OffscreenWindow(size: NSSize(width: 380, height: 500))
    private let view = AskConversationView(frame: NSRect(x: 0, y: 0, width: 380, height: 500))

    init() {
        window.contentView = view
    }

    private var page: MarkdownPreviewView {
        get throws { try #require(Self.views(in: view).compactMap { $0 as? MarkdownPreviewView }.first) }
    }

    private static func views(in view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + views(in: $0) }
    }

    private func show(answer: String = "", _ state: AskAnswerState = .running) {
        view.show(
            AskConversationContent(
                sessionID: "s1",
                agent: .claude,
                messages: [AskMessage(question: "What does this script do?", answer: answer)],
                answer: state,
                activity: .thinking,
                location: MarkdownLocation(path: "")
            )
        )
    }

    private func pageHeight() throws -> CGFloat {
        view.layoutSubtreeIfNeeded()
        return try page.frame.height
    }

    @Test("A page asked before it loaded answers nothing at once, and the first question shows")
    func firstQuestion() async throws {
        let page = try page
        #expect(await page.evaluate("await document.fonts.ready; return 1", [:]) == nil)
        show()
        #expect(await eventually { try pageHeight() > 40 })
    }

    @Test("A wide block of an answer scrolls sideways by a swipe over it", arguments: [wideCode, wideTable])
    func sidewaysScroll(answer: String) async throws {
        show(answer: answer, .done)
        #expect(await eventually { try pageHeight() > 80 })
        let scrolled = """
            const wide = [...document.querySelectorAll('#md-root *')]
                .find(e => e.scrollWidth > e.clientWidth + 1 && getComputedStyle(e).overflowX !== 'visible');
            if (!wide) return null;
            const box = wide.getBoundingClientRect();
            return [wide.scrollLeft, box.left + 40, box.top + box.height / 2];
            """
        let page = try page
        let before = try #require(await page.evaluate(scrolled, [:]) as? [Double])
        #expect(before[0] == 0)
        // WebKit scrolls a block only once a frame with it was drawn, which no script tells: a swipe before is lost.
        #expect(
            await eventually {
                guard let now = await page.evaluate(scrolled, [:]) as? [Double] else { return false }
                if now[0] == 0 { page.scrollWheel(with: try swipeLeft(at: NSPoint(x: now[1], y: now[2]))) }
                return now[0] > 0
            }
        )
    }

    private func swipeLeft(at point: NSPoint) throws -> NSEvent {
        let wheel = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -60, wheel3: 0)
        )
        let inWindow = try page.convert(point, to: nil)
        wheel.location = CGPoint(x: inWindow.x, y: (NSScreen.screens.first?.frame.height ?? 0) - inWindow.y)
        return try #require(NSEvent(cgEvent: wheel))
    }
}
