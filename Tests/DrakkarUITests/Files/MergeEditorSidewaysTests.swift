import AppKit
import DrakkarCore
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// The Merge… editor open in a window, and the views a test reads it by.
@MainActor
private struct OpenEditor {
    let window: NSWindow
    let dialog: DialogView
    let canvas: NSView
    let code: CodeTextView
    let columns: MergeEditorColumns

    init(_ input: MergeEditorInput) throws {
        window = Bench.window(with: FlippedView(), size: NSSize(width: 1400, height: 600))
        dialog = MergeEditor.show(input, in: window, onApply: { _ in }, onCancel: {})
        Bench.settle(window)
        Bench.settle(window)
        let scroll = try #require(
            Self.descendants(of: dialog).compactMap { $0 as? NSScrollView }.last { scroll in
                !(scroll.documentView.map { Self.descendants(of: $0).contains { $0 is NSScrollView } } ?? true)
            }
        )
        canvas = try #require(scroll.documentView)
        code = try #require(Self.descendants(of: canvas).compactMap { $0 as? CodeTextView }.first)
        columns = MergeEditorColumns(width: canvas.bounds.width, maxNumber: code.string.split(separator: "\n").count)
    }

    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// How far the code is scrolled sideways: the result's code view moves left by it.
    var offset: CGFloat {
        columns.codeX(.result) - code.convert(NSPoint.zero, to: canvas).x
    }

    /// Width of the code a column shows.
    var shown: CGFloat { columns.codeWidth(.result) }

    /// Turns the wheel over the rows by `delta` points, right and down positive.
    func wheel(by delta: NSSize) throws {
        let wheel = try #require(
            CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 2,
                wheel1: Int32(-delta.height),
                wheel2: Int32(-delta.width),
                wheel3: 0
            )
        )
        canvas.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        Bench.settle(window)
    }

    /// The control VoiceOver calls `label` furthest to the left.
    func leftmost(_ label: String) throws -> NSControl {
        try #require(
            Self.descendants(of: dialog).compactMap { $0 as? NSControl }
                .filter { $0.accessibilityLabel() == label }
                .min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        )
    }

    /// Whether the result's text at `offset` lies inside its column, the code's padding off each edge.
    func shows(resultOffset offset: Int) throws -> Bool {
        let caret = try #require(code.caretFrame(at: offset))
        let x = code.convert(caret.origin, to: canvas).x - columns.codeX(.result)
        return x >= MergeEditorMetrics.codePadding && x <= shown - MergeEditorMetrics.codePadding
    }

    /// The image of `rect` of the rows.
    func image(of rect: NSRect) throws -> Data {
        let rep = try #require(canvas.bitmapImageRepForCachingDisplay(in: rect))
        canvas.cacheDisplay(in: rect, to: rep)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    /// The colour drawn at `point` of the rows.
    func color(at point: NSPoint) throws -> NSColor {
        let rect = NSRect(x: point.x.rounded(.down), y: point.y.rounded(.down), width: 1, height: 1)
        let rep = try #require(canvas.bitmapImageRepForCachingDisplay(in: rect))
        canvas.cacheDisplay(in: rect, to: rep)
        return try #require(rep.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
    }
}

@MainActor
@Suite("Merge editor: long lines scroll sideways")
struct MergeEditorSidewaysTests {
    private static let long =
        "        let way = Way.merge(into: target, squash: prefs.squash, message: draft.message, timeout: 30)"

    /// A conflict on one line wider than a column: the left side changed `30`, the right `prefs.squash`.
    private static var input: MergeEditorInput {
        MergeEditorInput(
            path: "merge.swift",
            base: ["let a = 1", long, "let b = 2"].joined(separator: "\n"),
            left: ["let a = 1", long.replacingOccurrences(of: "30)", with: "60)"), "let b = 2"]
                .joined(separator: "\n"),
            right: ["let a = 1", long.replacingOccurrences(of: "prefs.squash", with: "true"), "let b = 2"]
                .joined(separator: "\n"),
            leftSide: MergeEditorInput.Side(name: "main", role: "yours"),
            rightSide: MergeEditorInput.Side(name: "feature", role: "theirs")
        )
    }

    /// Where the long line starts in the result's text, and where `prefs.squash` starts in it.
    private static let lineStart = ("let a = 1\n" as NSString).length
    private static let squash = (long as NSString).range(of: "prefs.squash").location

    private func isSame(_ one: NSColor, _ other: NSColor) -> Bool {
        let tolerance = 1.0 / 255
        return abs(one.redComponent - other.redComponent) <= tolerance
            && abs(one.greenComponent - other.greenComponent) <= tolerance
            && abs(one.blueComponent - other.blueComponent) <= tolerance
    }

    @Test("Opening on a conflict past the edge puts the caret at its line's start and leaves the code there")
    func opensAtLineStart() throws {
        let editor = try OpenEditor(Self.input)
        defer { editor.window.close() }
        #expect(editor.offset == 0)
        #expect(editor.code.selectedRange() == NSRange(location: Self.lineStart, length: 0))
        #expect(try editor.shows(resultOffset: Self.lineStart))
        #expect(try !editor.shows(resultOffset: Self.lineStart + Self.squash + "prefs.squash".utf16.count))
    }

    @Test("Moving to a conflict brings the code scrolled sideways back to the lines' start")
    func movingScrollsBack() throws {
        let editor = try OpenEditor(Self.input)
        defer { editor.window.close() }
        try editor.wheel(by: NSSize(width: 40, height: 0))
        #expect(editor.offset == 40)
        // The arrow takes a click, not a VoiceOver press.
        let next = try editor.leftmost("Next conflict")
        let point = next.convert(NSPoint(x: next.bounds.midX, y: next.bounds.midY), to: nil)
        let click = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: point,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: editor.window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 0
            )
        )
        next.mouseUp(with: click)
        Bench.settle(editor.window)
        #expect(editor.offset == 0)
        #expect(editor.code.selectedRange() == NSRange(location: Self.lineStart, length: 0))
    }

    @Test("A conflict whose first row marks nothing puts the caret at the start of that row, not on a word below")
    func opensAtFirstRow() throws {
        let base = ["let a = 1", "let x = 0", Self.long, "let b = 2"]
        var left = base
        left[1] = "let x = 0 "
        left[2] = Self.long.replacingOccurrences(of: "30)", with: "60)")
        var right = base
        right[2] = Self.long.replacingOccurrences(of: "prefs.squash", with: "true")
        let model = MergeEditorModel(base: base, left: left, right: right)
        try #require(model.changes.map(\.kind) == [.conflict])
        #expect(model.changes[0].changedWords(of: .left, line: 0).isEmpty)
        #expect(model.changes[0].changedBaseWords(line: 0).isEmpty)
        let editor = try OpenEditor(
            MergeEditorInput(
                path: "merge.swift",
                base: base.joined(separator: "\n"),
                left: left.joined(separator: "\n"),
                right: right.joined(separator: "\n"),
                leftSide: MergeEditorInput.Side(name: "main", role: "yours"),
                rightSide: MergeEditorInput.Side(name: "feature", role: "theirs")
            )
        )
        defer { editor.window.close() }
        #expect(editor.offset == 0)
        #expect(editor.code.selectedRange() == NSRange(location: Self.lineStart, length: 0))
    }

    @Test("The wheel sideways moves the code of every column, the numbers stay; up and down it does not")
    func wheel() throws {
        let editor = try OpenEditor(Self.input)
        defer { editor.window.close() }
        let advance = CodeTextView.columnWidth
        let rowTop = MergeEditorMetrics.bodyPadding + MergeEditorMetrics.row
        // Under the baseline, where the letters leave a word's mark bare.
        let y = rowTop + CodeTextView.centredBaseline - FilesFonts.code.descender / 2
        let rightText = editor.columns.codeX(.right) + MergeEditorMetrics.codePadding
        // The middle of `true` on the right, and a spot of its band over the letters and the marks.
        func trueX(at offset: CGFloat) -> CGFloat { rightText + (CGFloat(Self.squash) + 2.5) * advance - offset }
        let band = NSPoint(x: rightText + 2 * advance, y: rowTop + 1)
        let slot = editor.columns.numbers(of: .left)
        let numbers = NSRect(
            x: slot.lowerBound,
            y: rowTop,
            width: slot.upperBound - slot.lowerBound,
            height: MergeEditorMetrics.row
        )
        let numbersBefore = try editor.image(of: numbers)
        // The editor opens with the code at the lines' start: first bring `true` to the middle of its column.
        try editor.wheel(by: NSSize(width: CGFloat(Self.squash) * advance - editor.shown / 2, height: 0))
        let before = editor.offset
        #expect(before > 0)
        let oldX = trueX(at: before)
        #expect(!isSame(try editor.color(at: NSPoint(x: oldX, y: y)), try editor.color(at: band)))

        try editor.wheel(by: NSSize(width: 40, height: 0))
        #expect(editor.offset == before + 40)
        #expect(!isSame(try editor.color(at: NSPoint(x: trueX(at: before + 40), y: y)), try editor.color(at: band)))
        #expect(isSame(try editor.color(at: NSPoint(x: oldX, y: y)), try editor.color(at: band)))
        #expect(try editor.image(of: numbers) == numbersBefore)
        // The result's text scrolled past its column's left edge is cut at the code's padding, as on the sides.
        let padding = editor.columns.codeX(.result) + MergeEditorMetrics.codePadding / 2
        for row in stride(from: rowTop + 1, to: rowTop + MergeEditorMetrics.row - 1, by: 2) {
            #expect(
                isSame(
                    try editor.color(at: NSPoint(x: padding, y: row)),
                    try editor.color(at: NSPoint(x: padding, y: rowTop + 1))
                )
            )
        }

        try editor.wheel(by: NSSize(width: 0, height: 30))
        #expect(editor.offset == before + 40)
        try editor.wheel(by: NSSize(width: -10_000, height: 0))
        #expect(editor.offset == 0)
    }

    @Test("Three scrollers under the columns show while the code moves, together; a knob dragged moves it")
    func scrollers() throws {
        let editor = try OpenEditor(Self.input)
        defer { editor.window.close() }
        let scrollers = OpenEditor.descendants(of: editor.dialog).compactMap { $0 as? ChromeScroller }
            .filter { $0.frame.width > $0.frame.height }
            .sorted { $0.frame.minX < $1.frame.minX }
        try #require(scrollers.count == 3)
        for (column, scroller) in zip(MergeEditorLayout.Column.allCases, scrollers) {
            #expect(scroller.frame.minX == editor.columns.codeX(column))
            let room = column == .right ? ScrollerMetrics.strip : 0
            #expect(scroller.frame.width == editor.columns.codeWidth(column) - room)
            #expect(scroller.isScrollable)
        }
        // The rows stop above the strip the scrollers take clicks in.
        let clip = try #require(editor.canvas.enclosingScrollView?.contentView)
        #expect(clip.convert(clip.bounds, to: scrollers[0].superview).maxY <= scrollers[0].frame.minY)
        try editor.wheel(by: NSSize(width: 40, height: 0))
        for scroller in scrollers {
            #expect(scroller.isShown)
            #expect(scroller.doubleValue == scrollers[0].doubleValue && scroller.doubleValue > 0)
        }
        // The knob is drawn across its middle.
        let knob = scrollers[0].knobFrame
        let rep = try #require(scrollers[0].bitmapImageRepForCachingDisplay(in: scrollers[0].bounds))
        scrollers[0].cacheDisplay(in: scrollers[0].bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / scrollers[0].bounds.width
        let inked = (0..<rep.pixelsHigh).filter { row in
            (rep.colorAt(x: Int(knob.midX * scale), y: row)?.alphaComponent ?? 0) > 0
        }
        #expect(!inked.isEmpty)

        scrollers[2].doubleValue = 1
        scrollers[2].sendAction(scrollers[2].action, to: scrollers[2].target)
        Bench.settle(editor.window)
        #expect(scrollers.allSatisfy { $0.doubleValue == 1 })
        let end = Self.lineStart + Self.long.utf16.count
        #expect(try editor.shows(resultOffset: end))
    }

    @Test("With code to scroll sideways the number columns reach the footer under the rows' strip; without, no ends")
    func gutterFoots() throws {
        let editor = try OpenEditor(Self.input)
        defer { editor.window.close() }
        let foots = OpenEditor.descendants(of: editor.dialog).compactMap { $0 as? MergeGutterFoot }
        try #require(foots.count == 2)
        let scrollers = OpenEditor.descendants(of: editor.dialog).compactMap { $0 as? ChromeScroller }
            .filter { $0.frame.width > $0.frame.height }
        let strip = try #require(scrollers.first).frame
        for (side, foot) in zip([MergeEditorModel.Side.left, .right], foots) {
            #expect(!foot.isHidden)
            #expect(foot.frame.minY == strip.minY && foot.frame.maxY == strip.maxY)
            let span = editor.columns.gutter(side).span
            #expect(foot.frame.minX == span.lowerBound && foot.frame.maxX == span.upperBound)
        }
    }

    @Test("Lines that fit keep the code in place and the scrollers hidden")
    func shortLines() throws {
        let editor = try OpenEditor(
            MergeEditorInput(
                path: "short.swift",
                base: "let a = 1\nlet b = 2",
                left: "let a = 3\nlet b = 2",
                right: "let a = 4\nlet b = 2",
                leftSide: MergeEditorInput.Side(name: "main", role: "yours"),
                rightSide: MergeEditorInput.Side(name: "feature", role: "theirs")
            )
        )
        defer { editor.window.close() }
        try editor.wheel(by: NSSize(width: 40, height: 0))
        #expect(editor.offset == 0)
        let scrollers = OpenEditor.descendants(of: editor.dialog).compactMap { $0 as? ChromeScroller }
            .filter { $0.frame.width > $0.frame.height }
        #expect(scrollers.count == 3 && scrollers.allSatisfy { !$0.isScrollable && !$0.isShown })
    }

    @Test("⌘→ in the result brings the code to the end of the long line")
    func caretToEnd() throws {
        let editor = try OpenEditor(Self.input)
        defer { editor.window.close() }
        try editor.wheel(by: NSSize(width: -10_000, height: 0))
        editor.code.setSelectedRange(NSRange(location: Self.lineStart, length: 0))
        Bench.settle(editor.window)
        #expect(editor.offset == 0)
        let arrow = String(Character(try #require(UnicodeScalar(NSRightArrowFunctionKey))))
        let key = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: .command,
                timestamp: 0,
                windowNumber: editor.window.windowNumber,
                context: nil,
                characters: arrow,
                charactersIgnoringModifiers: arrow,
                isARepeat: false,
                keyCode: 124
            )
        )
        editor.code.keyDown(with: key)
        Bench.settle(editor.window)
        let end = Self.lineStart + Self.long.utf16.count
        #expect(editor.code.selectedRange() == NSRange(location: end, length: 0))
        #expect(editor.offset > 0)
        #expect(try editor.shows(resultOffset: end))
    }

    @Test("Typing at the end of the longest line keeps the caret in sight as the line grows")
    func typingAtEnd() throws {
        let editor = try OpenEditor(Self.input)
        defer { editor.window.close() }
        let end = Self.lineStart + Self.long.utf16.count
        editor.code.setSelectedRange(NSRange(location: end, length: 0))
        Bench.settle(editor.window)
        let before = editor.offset
        editor.code.insertText(", retries: 3", replacementRange: editor.code.selectedRange())
        Bench.settle(editor.window)
        #expect(editor.offset > before)
        #expect(try editor.shows(resultOffset: end + ", retries: 3".utf16.count))
    }

    @Test("» with the code scrolled keeps it where it is")
    func takeKeepsOffset() throws {
        let editor = try OpenEditor(Self.input)
        defer { editor.window.close() }
        try editor.wheel(by: NSSize(width: 30, height: 0))
        let before = editor.offset
        #expect(before > 0)
        #expect(try editor.leftmost("Accept into Result").accessibilityPerformPress())
        Bench.settle(editor.window)
        #expect(editor.code.string.contains("timeout: 60)"))
        #expect(editor.offset == before)
    }
}
