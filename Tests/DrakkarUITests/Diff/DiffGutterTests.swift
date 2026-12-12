import AppKit
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

private let patch = [
    "diff --git a/app.py b/app.py",
    "--- a/app.py",
    "+++ b/app.py",
    "@@ -50,3 +50,3 @@",
    "     start()",
    "-    stop(now=True)",
    "+    stop(now=False)",
    "     done()",
].joined(separator: "\n")

/// A diff whose line 30 is long enough to scroll sideways, `MARKER` at its end and `begin` at its start.
private func makeView() -> DiffView {
    var lines = (1...100).map { "    step(\($0))" }
    lines[29] = "    begin(" + String(repeating: "argument, ", count: 40) + "MARKER)"
    lines[49] = "    start()"
    lines[50] = "    stop(now=False)"
    lines[51] = "    done()"
    let view = DiffView(options: DiffView.Options(lines: .review))
    view.frame = NSRect(x: 0, y: 0, width: 800, height: 400)
    view.mode = .wholeFile
    view.document = DiffDocument(diff: GitParser.unifiedDiff(patch)[0], newFileLines: lines)
    view.layoutSubtreeIfNeeded()
    return view
}

private func scroll(_ view: DiffView, toX x: CGFloat) {
    let clip = view.scrollView.contentView
    clip.scroll(to: NSPoint(x: x, y: clip.bounds.minY))
    view.scrollView.reflectScrolledClipView(clip)
}

@MainActor
@Suite("Diff gutter pinned while the code scrolls sideways")
struct DiffGutterTests {
    @Test("The gutter stays at the left edge and takes clicks there at any horizontal scroll")
    func gutterStaysPut() throws {
        let view = makeView()
        let content = view.content
        let columns = content.columns
        #expect(content.frame.width > view.scrollView.contentView.bounds.width)
        scroll(view, toX: 300)
        #expect(content.gutter.frame == NSRect(x: 300, y: 0, width: columns.codeX, height: content.bounds.height))
        #expect(content.isInGutter(305))
        #expect(!content.isInGutter(5))
        #expect(!content.isInGutter(300 + columns.gutterEnd))

        let row = try #require(view.rows.firstIndex { $0.line?.newNumber == 30 })
        let y = content.layout.top(of: row) + 1
        guard case .lineNumber(let line) = content.hit(at: NSPoint(x: 305, y: y)) else {
            Issue.record("expected the line number under the pinned gutter")
            return
        }
        #expect(line.newNumber == 30)
        #expect(content.hit(at: NSPoint(x: 5, y: y)) == nil)

        // Code scrolled under the gutter is out of reach: a press there is the first code shown.
        let firstShown = try #require(content.characterIndex(row: row, x: 300 + columns.codeX))
        #expect(firstShown > 0)
        #expect(content.characterIndex(row: row, x: 300 + columns.signX) == firstShown)

        scroll(view, toX: 0)
        #expect(content.gutter.frame.minX == 0)
        #expect(content.isInGutter(5))
    }

    @Test("Find scrolls sideways to a hit cut off at the end of a long line and back for one near the start")
    func findRevealsSideways() throws {
        let view = makeView()
        let clip = view.scrollView.contentView
        let matches = view.matches(of: TextQuery("MARKER")) + view.matches(of: TextQuery("begin"))
        #expect(matches.count == 2)
        let row = try #require(view.rows.firstIndex { $0.line?.newNumber == 30 })

        view.showFindMatches(matches, current: 0)
        let span = try #require(view.content.codeSpan(row: row, range: matches[0].range))
        #expect(clip.bounds.minX > 0)
        #expect(span.lowerBound >= clip.bounds.minX + view.content.columns.codeX)
        #expect(span.upperBound <= clip.bounds.maxX)

        view.showFindMatches(matches, current: 1)
        #expect(clip.bounds.minX == 0)
    }

    @Test("A view below a line stays across the visible part to the edge while the code scrolls sideways")
    func accessoryStaysPut() {
        let view = makeView()
        let clip = view.scrollView.contentView
        let note = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 30))
        view.setAccessory(note, below: .new(30))
        #expect(note.frame.minX == 0)
        #expect(note.frame.maxX == clip.bounds.maxX)
        scroll(view, toX: 300)
        #expect(note.frame.minX == 300)
        #expect(note.frame.maxX == clip.bounds.maxX)
        view.accessoryLayoutDidChange()
        #expect(note.frame.minX == 300)
        scroll(view, toX: 0)
        #expect(note.frame.minX == 0)
    }

    @Test("The sticky header keeps its line number in place and scrolls only its code sideways")
    func stickyHeaderNumberStays() throws {
        let metrics = DiffMetrics()
        let columns = DiffColumns(metrics: metrics, mode: .changes, maxNumber: 99)
        let header = DiffStickyHeaderView(
            metrics: metrics,
            renderer: DiffLineRenderer(font: metrics.codeFont, advance: metrics.advance),
            columns: columns
        )
        header.frame = NSRect(x: 0, y: 0, width: 600, height: metrics.rowHeight)
        header.definition = DiffScopes.Definition(
            line: 42,
            text: "def run(" + (1...40).map { "arg\($0)" }.joined(separator: ", ") + "):",
            indent: 0
        )
        let atStart = try pixels(of: header)
        header.scrollX = 200
        let scrolled = try pixels(of: header)
        let gutterWidth = Int(columns.codeX)
        // The number column draws the same; the code does not.
        #expect(atStart.columns(0..<gutterWidth) == scrolled.columns(0..<gutterWidth))
        #expect(atStart.columns(gutterWidth..<600) != scrolled.columns(gutterWidth..<600))
        // The number is there to stay: the column is not bare background.
        #expect(Set(atStart.columns(0..<gutterWidth).joined()).count > 1)
    }

    @Test("Revealing a span scrolls as little as it can, and back to the start when the span fits there")
    func revealScroll() {
        var columns = DiffColumns(gutter: DiffMetrics().gutter, mode: .changes, maxNumber: 99)
        columns.codeX = 100
        let reveal = { (span: Range<CGFloat>, scrollX: CGFloat) in
            columns.scrollX(revealing: span, from: scrollX, visibleWidth: 500, margin: 10)
        }
        // In view: no scroll.
        #expect(reveal(600..<650, 300) == 300)
        // Off to the right: its end comes in with the margin.
        #expect(reveal(900..<950, 300) == 460)
        // Off to the left, under the gutter: its start comes in right of the gutter.
        #expect(reveal(650..<680, 700) == 540)
        // Fits from the start: back to 0.
        #expect(reveal(150..<200, 400) == 0)
        // Wider than the code shown: its start.
        #expect(reveal(1000..<1600, 0) == 890)
    }
}

/// The view drawn at one point per pixel, as rows of 32-bit pixels.
private struct Pixels {
    let rows: [[UInt32]]

    func columns(_ range: Range<Int>) -> [[UInt32]] {
        rows.map { Array($0[range]) }
    }
}

@MainActor
private func pixels(of view: NSView) throws -> Pixels {
    let width = Int(view.bounds.width)
    let height = Int(view.bounds.height)
    let bitmap = try #require(
        NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: width * 4,
            bitsPerPixel: 32
        )
    )
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let data = try #require(bitmap.bitmapData)
    let rows = (0..<height).map { y in
        (0..<width).map { x in
            let offset = (y * width + x) * 4
            return UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16 | UInt32(data[offset + 2]) << 8
                | UInt32(data[offset + 3])
        }
    }
    return Pixels(rows: rows)
}
