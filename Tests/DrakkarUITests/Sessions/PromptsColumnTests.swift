import AppKit
import DrakkarModel
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Prompts column")
struct PromptsColumnTests {
    private func outline(_ count: Int) -> [PromptOutline] {
        (0..<count).map { PromptOutline(text: "Prompt \($0)", date: nil, result: "answer") }
    }

    @Test("The rows keep the list's whole width, whether they scroll or not, and their text stays off the scroller")
    func rowsKeepTheirWidth() throws {
        let column = PromptsColumn()
        column.frame = NSRect(x: 0, y: 0, width: 300, height: 400)
        let scroll = try #require(column.subviews.lazy.compactMap { $0 as? NSScrollView }.first)
        scroll.scrollerStyle = .legacy
        column.show(outline(60), current: nil, matches: [])
        column.layoutSubtreeIfNeeded()
        let rows = try #require(scroll.documentView)
        #expect(rows.frame.height > scroll.frame.height)
        #expect(rows.frame.width == scroll.frame.width)
        typealias Dims = SessionScreenMetrics
        #expect(Dims.promptsListPadding + Dims.promptPaddingH >= ScrollerMetrics.strip)

        column.show(outline(1), current: nil, matches: [])
        column.layoutSubtreeIfNeeded()
        #expect(rows.frame.width == scroll.frame.width)
    }
}
