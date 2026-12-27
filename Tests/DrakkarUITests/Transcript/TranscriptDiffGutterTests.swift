import AppKit
import DrakkarModel
import Testing

@testable import DrakkarUI

/// Round numbers so points are easy to aim: 10 pt cells, 20 pt rows, 20 pt gutter.
private func geometry(width: CGFloat = 400) -> TranscriptGeometry {
    TranscriptGeometry(
        width: width,
        charWidth: 10,
        lineHeight: 20,
        gutterWidth: 20,
        paddingTop: 12,
        paddingLeft: 20,
        paddingRight: 20,
        paddingBottom: 24,
        itemGap: 10,
        promptGap: 22,
        cardPadding: CGSize(width: 10, height: 8),
        cardMarginBottom: 8,
        cardMarkerWidth: 20,
        cardTimeWidth: 0,
        stripBarSpace: 12,
        diffGutter: DiffGutter(
            numberColumns: .oldAndNew,
            advance: 10,
            noteInset: 0,
            noteColumn: 0,
            minimumNumberDigits: 2,
            numberPadding: 8,
            signColumn: 20,
            finalNumberPadding: 10,
            finalBarWidth: 3,
            finalBarGap: 15
        ),
        diffFoldHeight: 24
    )
}

/// Digits, so any slice of the line reads as where it starts: offset 30 is `0`, 31 is `1`.
private let longLine = (0..<100).map { String($0 % 10) }.joined()

/// An edit of one line, added: `longLine`, ten times wider than a 400-point view.
private func makeEdit(_ text: String = longLine) -> FileEdit {
    let hunk = Hunk(
        oldStart: 1,
        oldCount: 0,
        newStart: 1,
        newCount: 1,
        header: "",
        lines: [DiffLine(kind: .added, text: text, oldNumber: nil, newNumber: 1)]
    )
    return FileEdit(id: "1", path: "a.py", hunks: [hunk], additions: 1, deletions: 0)
}

@MainActor
@Suite("Transcript diff numbers pinned while the code scrolls sideways")
struct TranscriptDiffGutterTests {
    private func makeDocument(_ edit: FileEdit = makeEdit(), geometry: TranscriptGeometry = geometry())
        -> TranscriptDocument
    {
        let document = TranscriptDocument(builder: TranscriptBlockBuilder())
        document.geometry = geometry
        document.update([.edit(edit)])
        document.setExpanded(true, block: 0)
        return document
    }

    /// The strip of the edit's code and the index of the row of its long line.
    private func strip(of document: TranscriptDocument) throws -> (strip: TranscriptStrip, row: Int) {
        let layout = document.blocks[0].layout
        let strip = try #require(layout.strips.first)
        let row = try #require(layout.rows.lastIndex { $0.line == layout.rows[strip.rows.lowerBound].line })
        return (strip, row)
    }

    @Test("A press on the numbers of a diff line scrolled sideways lands at the first code shown")
    func pressOnNumbers() throws {
        let document = makeDocument()
        let (strip, rowIndex) = try strip(of: document)
        let row = document.blocks[0].layout.rows[rowIndex]
        let geometry = geometry()
        // 76 points of numbers and sign.
        let codeX = geometry.textX(level: 1) + 76
        let y = geometry.paddingTop + row.y + geometry.lineHeight / 2
        document.setOffset(300, of: strip, block: 0)
        let onNumber = try #require(document.position(at: CGPoint(x: geometry.textX(level: 1) + 15, y: y)))
        #expect(onNumber == TranscriptPosition(block: 0, line: row.line, offset: 30))
        let onSign = try #require(document.position(at: CGPoint(x: codeX - 5, y: y)))
        #expect(onSign == onNumber)
        let inCode = try #require(document.position(at: CGPoint(x: codeX + 20, y: y)))
        #expect(inCode == TranscriptPosition(block: 0, line: row.line, offset: 32))
    }

    @Test("A drag from the numbers of a diff line scrolled sideways copies the code shown, without numbers")
    func copyAtOffset() throws {
        let document = makeDocument()
        let (strip, rowIndex) = try strip(of: document)
        let row = document.blocks[0].layout.rows[rowIndex]
        let geometry = geometry()
        let codeX = geometry.textX(level: 1) + 76
        let y = geometry.paddingTop + row.y + geometry.lineHeight / 2
        document.setOffset(300, of: strip, block: 0)
        let anchor = try #require(document.position(at: CGPoint(x: geometry.textX(level: 1) + 5, y: y)))
        let head = try #require(document.position(at: CGPoint(x: codeX + 50, y: y)))
        document.selection = TranscriptSelection(anchor: anchor, head: head)
        #expect(document.selectedText == "01234")
        #expect(document.selectedRange(block: 0, line: row.line) == 30..<35)
    }

    @Test("Search scrolls a match under the numbers out from under them, and one past the right edge in")
    func revealRightOfNumbers() throws {
        let text =
            String(repeating: "a", count: 30) + "needle" + String(repeating: "b", count: 30) + "pin"
            + String(repeating: "c", count: 40)
        let document = makeDocument(makeEdit(text))
        let (strip, _) = try strip(of: document)
        let pinned: CGFloat = 76
        document.search("needle")
        let needle = try #require(document.matches.first)
        // Scrolled so the match starts under the numbers, though right of the strip's left edge.
        document.setOffset(330, of: strip, block: 0)
        let (_, span) = try #require(document.span(of: needle))
        #expect(span.lowerBound - 330 < pinned)
        let (_, toNeedle) = try #require(document.offset(revealing: needle))
        document.setOffset(toNeedle, of: strip, block: 0)
        let offset = document.offset(of: strip, block: 0)
        #expect(span.lowerBound - offset >= pinned)
        #expect(span.upperBound - offset <= strip.visibleWidth)
        #expect(document.offset(revealing: needle) == nil)

        document.search("pin")
        let pin = try #require(document.matches.first)
        document.setOffset(0, of: strip, block: 0)
        let (_, pinSpan) = try #require(document.span(of: pin))
        let (_, toPin) = try #require(document.offset(revealing: pin))
        document.setOffset(toPin, of: strip, block: 0)
        let pinOffset = document.offset(of: strip, block: 0)
        #expect(pinSpan.lowerBound - pinOffset >= pinned)
        #expect(pinSpan.upperBound - pinOffset <= strip.visibleWidth)
    }

    @Test("The numbers and sign draw in place at any sideways scroll; the code moves under them")
    func numbersStayPut() throws {
        let style = TranscriptStyle()
        let geometry = style.geometry(width: 600)
        let document = makeDocument(geometry: geometry)
        let (strip, rowIndex) = try strip(of: document)
        let layout = document.blocks[0].layout
        let row = layout.rows[rowIndex]
        let line = document.blocks[0].content.lines[row.line]
        let canvas = TranscriptCanvas(document: document, style: style)
        canvas.frame = NSRect(
            x: 0,
            y: 0,
            width: geometry.width,
            height: (geometry.paddingTop + document.contentHeight + geometry.paddingBottom).rounded(.up)
        )
        let top = Int(geometry.paddingTop + document.tops[0] + row.y)
        let rows = top..<(top + Int(geometry.lineHeight))
        let codeX = Int((geometry.textX(of: line, row: row, inCard: false)).rounded(.down))
        let atStart = try pixels(of: canvas).region(rows: rows, columns: 0..<codeX)
        let codeAtStart = try pixels(of: canvas).region(rows: rows, columns: codeX..<Int(geometry.width))

        document.setOffset(200, of: strip, block: 0)
        canvas.needsDisplay = true
        #expect(try pixels(of: canvas).region(rows: rows, columns: 0..<codeX) == atStart)
        #expect(try pixels(of: canvas).region(rows: rows, columns: codeX..<Int(geometry.width)) != codeAtStart)
        // The number and sign are there to stay: the columns are not bare fill.
        #expect(Set(atStart.joined()).count > 2)
    }
}

/// The view drawn at one point per pixel, as rows of 32-bit pixels.
private struct Pixels {
    let rows: [[UInt32]]

    func region(rows range: Range<Int>, columns: Range<Int>) -> [[UInt32]] {
        rows[range].map { Array($0[columns]) }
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
