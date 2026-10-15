import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Caret line band")
struct LineBandTests {
    private func view(_ text: String) -> CodeTextView {
        let view = CodeTextView.make()
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 400)
        view.string = text
        if let layout = view.textLayoutManager, let content = layout.textContentManager {
            layout.ensureLayout(for: content.documentRange)
        }
        return view
    }

    private func length(_ text: String) -> Int { (text as NSString).length }

    @Test(
        "At the end of a last line without a newline the band is on that line",
        arguments: ["one\ntwo\nlast", "one\ntwo\nйцвйцвцйвцйв"]
    )
    func endOfLastLine(text: String) throws {
        let view = view(text)
        let lastLineStart = length("one\ntwo\n")
        let start = try #require(view.lineBand(at: lastLineStart))
        let end = try #require(view.lineBand(at: length(text)))
        #expect(end.minY == start.minY)
        #expect(start.minY == 2 * FilesMetrics.codeLineHeight)
    }

    @Test(
        "After a final newline the band is on the empty line under the last one",
        arguments: ["one\nlast\n", "one\nйцвйцвцйвцйв\n"]
    )
    func afterFinalNewline(text: String) throws {
        let view = view(text)
        let lastLine = try #require(view.lineBand(at: 4))
        let empty = try #require(view.lineBand(at: length(text)))
        #expect(lastLine.minY == FilesMetrics.codeLineHeight)
        #expect(empty.minY == 2 * FilesMetrics.codeLineHeight)
    }

    @Test("An empty document has its band on the first line")
    func emptyDocument() throws {
        let band = try #require(view("").lineBand(at: 0))
        #expect(band.minY == 0)
    }
}
