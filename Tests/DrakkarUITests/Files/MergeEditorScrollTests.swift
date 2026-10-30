import AppKit
import DrakkarCore
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// A file whose left side put 300 lines in after line 5 and changed lines 40, 60 and 75; the right side changed
/// line 20.
private enum Insertion {
    static let base = (0..<80).map { "line \($0)" }
    static let inserted = (0..<300).map { "inserted \($0)" }
    static let changed = [40, 60, 75]

    static var left: [String] {
        var lines = base
        for line in changed { lines[line] = "left \(line)" }
        lines.insert(contentsOf: inserted, at: 5)
        return lines
    }

    static var right: [String] {
        var lines = base
        lines[20] = "right 20"
        return lines
    }

    /// The left line of a base line under the insertion.
    static func leftLine(of line: Int) -> Int { line + (line >= 5 ? inserted.count : 0) }

    static var model: MergeEditorModel {
        var model = MergeEditorModel(base: base, left: left, right: right)
        model.isCollapsed = false
        return model
    }

    static var input: MergeEditorInput {
        MergeEditorInput(
            path: "insertion.txt",
            base: base.joined(separator: "\n"),
            left: left.joined(separator: "\n"),
            right: right.joined(separator: "\n"),
            leftSide: MergeEditorInput.Side(name: "main", role: "yours"),
            rightSide: MergeEditorInput.Side(name: "feature", role: "theirs")
        )
    }
}

@MainActor
@Suite("Merge editor: the columns scroll together")
struct MergeEditorScrollTests {
    private typealias Dims = MergeEditorMetrics
    private typealias Column = MergeEditorLayout.Column

    private static let viewport: CGFloat = 400
    private static var anchor: CGFloat { viewport * Dims.anchor }

    /// Where a column's `line` is drawn on the axis scrolled to `offset`.
    private func drawnTop(
        of line: Int,
        in column: Column,
        at offset: CGFloat,
        _ layout: MergeEditorLayout
    ) throws -> CGFloat {
        let top = try #require(layout.column(column).top(of: line))
        return top + offset - layout.columnOffset(column, at: offset, viewport: Self.viewport)
    }

    /// The axis offsets from the top to the bottom, a point apart.
    private func offsets(_ layout: MergeEditorLayout) -> [CGFloat] {
        Array(stride(from: 0, through: layout.height - Self.viewport, by: 1))
    }

    @Test("Each column's offset only grows as the axis scrolls down, never faster than it, without jumps")
    func monotoneAndContinuous() {
        let layout = MergeEditorLayout(Insertion.model)
        for column in Column.allCases {
            var previous: CGFloat?
            for offset in offsets(layout) {
                let current = layout.columnOffset(column, at: offset, viewport: Self.viewport)
                if let previous {
                    #expect(current >= previous)
                    #expect(current - previous <= 1.000_1)
                }
                previous = current
            }
        }
    }

    @Test("Unchanged lines at the anchor stand side by side in every column, above the insertion and under it")
    func unchangedLinesMeet() throws {
        let layout = MergeEditorLayout(Insertion.model)
        // Lines 2 and 50 of the base at the anchor: one above the insertion, one under it.
        for line in [2, 50] {
            let axis = try #require(
                layout.bands.first { $0.kind == .unchanged && $0.lines.result.contains(line) }
            )
            let row = axis.top + CGFloat(line - axis.lines.result.lowerBound) * Dims.row
            let offset = max(0, row - Self.anchor)
            let result = try drawnTop(of: line, in: .result, at: offset, layout)
            #expect(try drawnTop(of: Insertion.leftLine(of: line), in: .left, at: offset, layout) == result)
            #expect(try drawnTop(of: line, in: .right, at: offset, layout) == result)
        }
    }

    @Test("While the insertion passes the anchor, the left column scrolls with the axis and the others wait")
    func insertionWaits() throws {
        let layout = MergeEditorLayout(Insertion.model)
        let band = try #require(layout.bands.first { $0.kind.change != nil && $0.lines.left.count == 300 })
        let start = band.top - Self.anchor + Dims.row
        let end = band.bottom - Self.anchor - Dims.row
        for column in [Column.result, .right] {
            #expect(
                layout.columnOffset(column, at: start, viewport: Self.viewport)
                    == layout.columnOffset(column, at: end, viewport: Self.viewport)
            )
        }
        let leftStart = layout.columnOffset(.left, at: start, viewport: Self.viewport)
        let leftEnd = layout.columnOffset(.left, at: end, viewport: Self.viewport)
        #expect(leftEnd - leftStart == end - start)
        // Every point of the band falls on the result's one point there.
        let point = try #require(layout.span(ofChange: band.kind.change ?? 0, in: .result)).lowerBound
        let span = layout.axisSpan(of: point, in: .result)
        #expect(span.lowerBound <= band.top && span.upperBound >= band.bottom)
    }

    @Test("At the top every column shows its first row; at the bottom each one's last row is in sight")
    func edges() {
        let layout = MergeEditorLayout(Insertion.model)
        let bottom = layout.height - Self.viewport
        for column in Column.allCases {
            #expect(layout.columnOffset(column, at: 0, viewport: Self.viewport) == 0)
            let offset = layout.columnOffset(column, at: bottom, viewport: Self.viewport)
            #expect(offset + Self.viewport >= layout.column(column).height)
            #expect(offset <= max(0, layout.column(column).height - Self.viewport))
        }
        // The tallest column runs as the axis does.
        #expect(layout.columnOffset(.left, at: bottom, viewport: Self.viewport) == bottom)
    }

    @Test("Bringing the result's rows into sight scrolls the least that shows them, in the result's own rows")
    func showsResultRows() throws {
        let layout = MergeEditorLayout(Insertion.model)
        let top = try #require(layout.column(.result).top(of: 70))
        let rows = top..<(top + Dims.row)
        let down = layout.offset(showing: rows, in: .result, from: 0, viewport: Self.viewport)
        let shown = layout.columnOffset(.result, at: down, viewport: Self.viewport)
        #expect(abs(shown + Self.viewport - rows.upperBound) < 0.001)
        #expect(layout.offset(showing: rows, in: .result, from: down, viewport: Self.viewport) == down)
        // Back up to line 6, just under the insertion: the axis stops where the result's rows get there, at the
        // insertion's end rather than its start.
        let six = try #require(layout.column(.result).top(of: 6))
        let up = layout.offset(showing: six..<(six + Dims.row), in: .result, from: down, viewport: Self.viewport)
        #expect(layout.columnOffset(.result, at: up, viewport: Self.viewport) == six)
        let band = try #require(layout.bands.first { $0.lines.left.count == 300 })
        #expect(up + Self.anchor >= band.bottom)
    }

    @Test("A change brought into sight has its first rows in every column at the anchor")
    func revealsChange() throws {
        let layout = MergeEditorLayout(Insertion.model)
        let changes = Insertion.model.changes
        let index = try #require(changes.firstIndex { $0.leftRange.contains(Insertion.leftLine(of: 60)) })
        let offset = try #require(layout.offset(revealing: index, viewport: Self.viewport))
        for column in Column.allCases {
            let span = try #require(layout.span(ofChange: index, in: column))
            let drawn = span.lowerBound + offset - layout.columnOffset(column, at: offset, viewport: Self.viewport)
            #expect(drawn == offset + Self.anchor)
        }
    }
}

/// The Merge… editor on the insertion, unchanged lines unfolded, and the views a test reads it by.
@MainActor
private struct OpenInsertion {
    let window: NSWindow
    let dialog: DialogView
    let scroll: NSScrollView
    let canvas: NSView
    let code: CodeTextView
    let columns: MergeEditorColumns
    let layout: MergeEditorLayout

    init() throws {
        window = Bench.window(with: FlippedView(), size: NSSize(width: 1400, height: 600))
        dialog = MergeEditor.show(Insertion.input, in: window, onApply: { _ in }, onCancel: {})
        Bench.settle(window)
        let unfold = try #require(
            Self.descendants(of: dialog).compactMap { $0 as? ChromeButton }
                .first { $0.accessibilityLabel() == "Expand unchanged" }
        )
        #expect(unfold.accessibilityPerformPress())
        Bench.settle(window)
        scroll = try #require(
            Self.descendants(of: dialog).compactMap { $0 as? NSScrollView }.last { scroll in
                !(scroll.documentView.map { Self.descendants(of: $0).contains { $0 is NSScrollView } } ?? true)
            }
        )
        canvas = try #require(scroll.documentView)
        code = try #require(Self.descendants(of: canvas).compactMap { $0 as? CodeTextView }.first)
        columns = MergeEditorColumns(width: canvas.bounds.width, maxNumber: Insertion.left.count)
        layout = MergeEditorLayout(Insertion.model)
        window.makeFirstResponder(code)
    }

    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The rows on screen, in the canvas.
    var visible: NSRect { scroll.contentView.bounds }

    /// How far the result's own rows are scrolled.
    var resultOffset: CGFloat { code.visibleRect.minY }

    func scroll(to y: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        Bench.settle(window)
    }

    /// The axis offset that puts the anchor `rows` rows under the band of the insertion.
    func offset(rowsUnderInsertion rows: Int) throws -> CGFloat {
        let band = try #require(layout.bands.first { $0.lines.left.count == Insertion.inserted.count })
        return band.bottom + CGFloat(rows) * MergeEditorMetrics.row - visible.height * MergeEditorMetrics.anchor
    }

    /// Where on the canvas the result's `line` starts.
    func resultTop(of line: Int) throws -> CGFloat {
        let lines = code.string.split(separator: "\n", omittingEmptySubsequences: false)
        return try resultTop(atOffset: lines.prefix(line).reduce(0) { $0 + $1.utf16.count + 1 })
    }

    func resultTop(atOffset offset: Int) throws -> CGFloat {
        let caret = try #require(code.caretFrame(at: offset))
        return code.convert(caret, to: canvas).minY
    }

    /// The left gutter's take button of the change of base `line`, in the canvas.
    func leftTake(ofLine line: Int) throws -> NSRect {
        let changes = Insertion.model.changes.filter { $0.canTake(.left) }
        let index = try #require(changes.firstIndex { $0.leftRange.contains(Insertion.leftLine(of: line)) })
        let gutter = columns.gutter(.left).span
        let frames = Self.descendants(of: canvas).compactMap { view -> NSRect? in
            guard let control = view as? NSControl, control.accessibilityLabel() == "Accept into Result" else {
                return nil
            }
            let frame = control.convert(control.bounds, to: canvas)
            return gutter.contains(frame.midX) ? frame : nil
        }
        try #require(frames.count == changes.count)
        return frames.sorted { $0.minY < $1.minY }[index]
    }

    var buttonTop: CGFloat { (MergeEditorMetrics.row - MergeEditorMetrics.rowButton) / 2 }

    /// The colour drawn at `point` of the rows.
    func color(at point: NSPoint) throws -> NSColor {
        let rect = NSRect(x: point.x.rounded(.down), y: point.y.rounded(.down), width: 1, height: 1)
        let rep = try #require(canvas.bitmapImageRepForCachingDisplay(in: rect))
        canvas.cacheDisplay(in: rect, to: rep)
        return try #require(rep.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
    }

    /// Whether the caret is on screen, its whole row.
    var showsCaret: Bool {
        guard let caret = code.caretFrame(at: code.selectedRange().location) else { return false }
        let frame = code.convert(caret, to: canvas)
        return frame.minY >= visible.minY - 0.5 && frame.maxY <= visible.maxY + 0.5
    }

    func press(_ keyCode: UInt16, _ scalar: Int) throws {
        let text = String(Character(try #require(UnicodeScalar(scalar))))
        let key = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: text,
                charactersIgnoringModifiers: text,
                isARepeat: false,
                keyCode: keyCode
            )
        )
        code.keyDown(with: key)
        Bench.settle(window)
    }
}

@MainActor
@Suite("Merge editor: scrolling past an insertion")
struct MergeEditorInsertionScrollTests {
    private func isSame(_ one: NSColor, _ other: NSColor) -> Bool {
        let tolerance = 1.0 / 255
        return abs(one.redComponent - other.redComponent) <= tolerance
            && abs(one.greenComponent - other.greenComponent) <= tolerance
            && abs(one.blueComponent - other.blueComponent) <= tolerance
    }

    @Test("While the insertion passes, the left column scrolls and the result waits; under it the lines meet again")
    func insertionPasses() throws {
        let editor = try OpenInsertion()
        defer { editor.window.close() }
        let take = try editor.leftTake(ofLine: 40)
        editor.scroll(to: 500)
        let result = editor.resultOffset
        editor.scroll(to: 2_000)
        #expect(editor.resultOffset == result)
        // The left column's rows ride on the axis: its button keeps its place on the canvas.
        #expect(try editor.leftTake(ofLine: 40) == take)

        editor.scroll(to: try editor.offset(rowsUnderInsertion: 10))
        #expect(editor.resultOffset > result)
        for line in [40, 60] {
            #expect(try editor.leftTake(ofLine: line).minY - editor.buttonTop == editor.resultTop(of: line))
        }
    }

    @Test("Under the insertion, the next change's Accept into Result lies on its first row in the left column")
    func takeOnItsRow() throws {
        let editor = try OpenInsertion()
        defer { editor.window.close() }
        editor.scroll(to: try editor.offset(rowsUnderInsertion: 30))
        let take = try editor.leftTake(ofLine: 40)
        #expect(editor.visible.contains(NSPoint(x: take.midX, y: take.midY)))
        // Past the text at the column's right, where only the rows' fill shows.
        let x = editor.columns.codeWidth(.left) - 4
        // Two rows up, an unchanged line.
        let background = try editor.color(at: NSPoint(x: x, y: take.midY - MergeEditorMetrics.row * 2))
        #expect(!isSame(try editor.color(at: NSPoint(x: x, y: take.midY)), background))
        #expect(isSame(try editor.color(at: NSPoint(x: x, y: take.minY - editor.buttonTop - 3)), background))
    }

    @Test("Typing and ↓ at the bottom of the result under the insertion keep the caret in sight, the columns lined up")
    func typingAndDown() throws {
        let editor = try OpenInsertion()
        defer { editor.window.close() }
        // An unchanged line: typing there keeps the changes waiting, their buttons in place.
        let line = Insertion.base.prefix(58).reduce(0) { $0 + $1.utf16.count + 1 }
        editor.code.setSelectedRange(NSRange(location: line, length: 0))
        Bench.settle(editor.window)
        #expect(!editor.showsCaret)
        editor.code.insertText("x", replacementRange: editor.code.selectedRange())
        Bench.settle(editor.window)
        #expect(editor.showsCaret)
        let caret = try editor.resultTop(atOffset: editor.code.selectedRange().location)
        #expect(abs(caret + MergeEditorMetrics.row - editor.visible.maxY) < 1)
        for _ in 0..<21 {
            try editor.press(125, NSDownArrowFunctionKey)
            #expect(editor.showsCaret)
        }
        #expect(editor.code.selectedRange().location > (editor.code.string as NSString).length - 10)
        for line in [60, 75] {
            #expect(try editor.leftTake(ofLine: line).minY - editor.buttonTop == editor.resultTop(of: line))
        }
    }

    @Test("⇟ in the result moves its rows by a page while the insertion passes; a drag under it brings rows up")
    func pageAndDrag() throws {
        let editor = try OpenInsertion()
        defer { editor.window.close() }
        #expect(editor.resultOffset == 0)
        try editor.press(121, NSPageDownFunctionKey)
        let page = editor.visible.height - editor.scroll.verticalPageScroll
        #expect(abs(editor.resultOffset - page) < 1)
        let below = editor.code.convert(NSPoint(x: 40, y: editor.code.visibleRect.maxY + 50), to: nil)
        let drag = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDragged,
                location: below,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: editor.window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
        #expect(editor.code.autoscroll(with: drag))
        Bench.settle(editor.window)
        #expect(abs(editor.resultOffset - page - 50) < 1)
    }
}
