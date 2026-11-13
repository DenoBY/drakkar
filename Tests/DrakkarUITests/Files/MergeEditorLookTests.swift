import AppKit
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Merge editor: fills of waiting changes, outlines and markers of resolved ones")
struct MergeEditorLookTests {
    /// A change of the left side on row 1, a conflict on row 3.
    private static let input = MergeEditorInput(
        path: "values.swift",
        base: "let a = 1\nlet b = 2\nlet c = 3\nlet d = 4\nlet e = 5",
        left: "let a = 1\nlet b = 20\nlet c = 3\nlet d = 40\nlet e = 5",
        right: "let a = 1\nlet b = 2\nlet c = 3\nlet d = 400\nlet e = 5",
        leftSide: MergeEditorInput.Side(name: "main", role: "yours"),
        rightSide: MergeEditorInput.Side(name: "feature", role: "theirs")
    )

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private func canvas(of dialog: NSView) throws -> NSView {
        let scroll = try #require(
            descendants(of: dialog).compactMap { $0 as? NSScrollView }.last { scroll in
                !(scroll.documentView.map { descendants(of: $0).contains { $0 is NSScrollView } } ?? true)
            }
        )
        return try #require(scroll.documentView)
    }

    private func color(of view: NSView, at point: NSPoint) throws -> NSColor {
        let rect = NSRect(x: point.x.rounded(.down), y: point.y.rounded(.down), width: 1, height: 1)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: rep)
        return try #require(rep.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
    }

    private func isSame(_ one: NSColor, _ other: NSColor) -> Bool {
        let tolerance = 1.0 / 255
        return abs(one.redComponent - other.redComponent) <= tolerance
            && abs(one.greenComponent - other.greenComponent) <= tolerance
            && abs(one.blueComponent - other.blueComponent) <= tolerance
    }

    private func rowTop(_ line: Int) -> CGFloat {
        MergeEditorMetrics.bodyPadding + CGFloat(line) * MergeEditorMetrics.row
    }

    @Test("A waiting conflict fills its rows red across the column and through the gutter, over the gutter's edge")
    func conflictFill() throws {
        let window = Bench.window(with: FlippedView(), size: NSSize(width: 1400, height: 600))
        defer { window.close() }
        let dialog = MergeEditor.show(Self.input, in: window, onApply: { _ in }, onCancel: {})
        Bench.settle(window)
        let canvas = try canvas(of: dialog)
        let columns = MergeEditorColumns(width: canvas.bounds.width, maxNumber: 5)
        let gutter = columns.gutter(.left)
        let conflict = rowTop(3) + MergeEditorMetrics.row / 2
        let unchanged = rowTop(2) + MergeEditorMetrics.row / 2
        let code = try color(of: canvas, at: NSPoint(x: gutter.span.lowerBound - 20.5, y: conflict))
        let inGutter = try color(of: canvas, at: NSPoint(x: gutter.span.lowerBound + 2.5, y: conflict))
        for fill in [code, inGutter] {
            #expect(fill.redComponent - fill.greenComponent > 0.08)
            #expect(abs(fill.greenComponent - fill.blueComponent) < 0.03)
        }
        // The gutter's edge shows on an unchanged row and gives way to the fill on the conflict's.
        let edge = gutter.span.lowerBound + 0.5
        let chrome = try color(of: canvas, at: NSPoint(x: gutter.span.lowerBound + 2.5, y: unchanged))
        #expect(!isSame(try color(of: canvas, at: NSPoint(x: edge, y: unchanged)), chrome))
        #expect(isSame(try color(of: canvas, at: NSPoint(x: edge, y: conflict)), inGutter))
    }

    @Test("A taken change keeps a dotted outline in its marker's tone, one point in three, opaque over the gutter")
    func dottedOutline() throws {
        let window = Bench.window(with: FlippedView(), size: NSSize(width: 1400, height: 600))
        defer { window.close() }
        let dialog = MergeEditor.show(Self.input, in: window, onApply: { _ in }, onCancel: {})
        Bench.settle(window)
        let canvas = try canvas(of: dialog)
        let take = try #require(
            descendants(of: canvas).compactMap { $0 as? NSControl }
                .filter { $0.accessibilityLabel() == "Accept into Result" }
                .min { $0.convert($0.bounds, to: canvas).minY < $1.convert($1.bounds, to: canvas).minY }
        )
        #expect(take.accessibilityPerformPress())
        Bench.settle(window)
        let columns = MergeEditorColumns(width: canvas.bounds.width, maxNumber: 5)
        let gutter = columns.gutter(.left)
        // Bare rows of an unchanged line: the code's background and the gutter's.
        let background = try color(of: canvas, at: NSPoint(x: gutter.span.lowerBound - 20.5, y: rowTop(2) + 11))
        let chrome = try color(of: canvas, at: NSPoint(x: gutter.span.lowerBound + 2.5, y: rowTop(2) + 11))
        // The dots lie in the point above the row's top border, at x = 3k.
        let above = rowTop(1) - 0.5
        let dot = try color(of: canvas, at: NSPoint(x: 30.5, y: above))
        #expect(dot.blueComponent - dot.redComponent > 0.1)
        #expect(isSame(try color(of: canvas, at: NSPoint(x: 31.5, y: above)), background))
        #expect(isSame(try color(of: canvas, at: NSPoint(x: 32.5, y: above)), background))
        #expect(isSame(try color(of: canvas, at: NSPoint(x: 33.5, y: above)), dot))
        // The fill is gone.
        let row = NSPoint(x: gutter.span.lowerBound - 20.5, y: rowTop(1) + 11)
        #expect(isSame(try color(of: canvas, at: row), background))
        // Through the gutter the dots keep their colour and their step.
        let flat = ((gutter.span.lowerBound + 2) / 3).rounded(.up) * 3
        #expect(isSame(try color(of: canvas, at: NSPoint(x: flat + 0.5, y: above)), dot))
        #expect(isSame(try color(of: canvas, at: NSPoint(x: flat + 1.5, y: above)), chrome))
        // The result's line taken in place of a base line gets the blue marker.
        let strip = try #require(gutter.markerStrip)
        let marker = try color(of: canvas, at: NSPoint(x: strip.lowerBound + 4.5, y: rowTop(1) + 11))
        #expect(marker.blueComponent - marker.redComponent > 0.1)
        #expect(!isSame(marker, chrome))
    }

    @Test(
        "The gutters show × » on the left and « × on the right; the side a half-taken conflict waits on, × and append"
    )
    func gutterButtons() throws {
        let window = Bench.window(with: FlippedView(), size: NSSize(width: 1400, height: 600))
        defer { window.close() }
        let dialog = MergeEditor.show(Self.input, in: window, onApply: { _ in }, onCancel: {})
        Bench.settle(window)
        let canvas = try canvas(of: dialog)
        let columns = MergeEditorColumns(width: canvas.bounds.width, maxNumber: 5)
        // The labels of the buttons on the conflict's row in a gutter, left to right.
        func labels(_ side: MergeEditorModel.Side) -> [String] {
            let span = columns.gutter(side).span
            let row = rowTop(3)..<rowTop(4)
            let placed: [(label: String, frame: NSRect)] = descendants(of: canvas).compactMap { view in
                guard let control = view as? NSControl, let label = control.accessibilityLabel() else { return nil }
                return (label, control.convert(control.bounds, to: canvas))
            }
            return placed.filter { span.contains($0.frame.midX) && row.contains($0.frame.midY) }
                .sorted { $0.frame.minX < $1.frame.minX }
                .map(\.label)
        }
        #expect(labels(.left) == ["Ignore", "Accept into Result"])
        #expect(labels(.right) == ["Accept into Result", "Ignore"])
        // The conflict's in the left gutter, the lowest one there.
        let take = try #require(
            descendants(of: canvas).compactMap { $0 as? NSControl }
                .filter {
                    $0.accessibilityLabel() == "Accept into Result"
                        && columns.gutter(.left).span.contains($0.convert($0.bounds, to: canvas).midX)
                }
                .max { $0.convert($0.bounds, to: canvas).minY < $1.convert($1.bounds, to: canvas).minY }
        )
        #expect(take.accessibilityPerformPress())
        Bench.settle(window)
        #expect(labels(.left).isEmpty)
        #expect(labels(.right) == ["Append to Result", "Ignore"])
    }

    /// A change of the left side on row 1, of the right side on row 5, conflicts on rows 3 and 7.
    private static let disk = MergeEditorInput(
        path: "daemon/values.py",
        tag: "changed on disk",
        base: "a = 1\nb = 2\nc = 3\nd = 4\ne = 5\nf = 6\ng = 7\nh = 8\ni = 9",
        left: "a = 1\nb = 20\nc = 3\nd = 40\ne = 5\nf = 6\ng = 7\nh = 80\ni = 9",
        right: "a = 1\nb = 2\nc = 3\nd = 400\ne = 5\nf = 60\ng = 7\nh = 800\ni = 9",
        leftSide: MergeEditorInput.Side(name: "You", role: "not saved"),
        rightSide: MergeEditorInput.Side(name: AgentKind.claude.name, role: "on disk", agent: .claude),
        resultRole: "your tab after Apply",
        takesNonConflicting: true
    )

    private func labels(_ text: String, in view: NSView) -> [TextLabel] {
        descendants(of: view).compactMap { $0 as? TextLabel }
            .filter { $0.stringValue == text && !$0.isHiddenOrHasHiddenAncestor }
    }

    @Test("Non-conflicting changes taken on opening leave only the conflicts, the first one current, nothing to undo")
    func takesNonConflicting() throws {
        let window = Bench.window(with: FlippedView(), size: NSSize(width: 1400, height: 600))
        defer { window.close() }
        let dialog = MergeEditor.show(Self.disk, in: window, onApply: { _ in }, onCancel: {})
        Bench.settle(window)
        let code = try #require(descendants(of: dialog).compactMap { $0 as? CodeTextView }.first)
        let opened = "a = 1\nb = 20\nc = 3\nd = 4\ne = 5\nf = 60\ng = 7\nh = 8\ni = 9"
        #expect(code.string == opened)
        #expect(labels("2 conflicts left", in: dialog).count == 1)
        #expect(code.undoManager?.canUndo == false)
        // ↓ from the first conflict lands on the second; from none or the second it would land on the first.
        let next = try #require(
            descendants(of: dialog).compactMap { $0 as? NSControl }.first { $0.accessibilityLabel() == "Next conflict" }
        )
        let point = next.convert(NSPoint(x: next.bounds.midX, y: next.bounds.midY), to: nil)
        let click = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: point,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 0
            )
        )
        next.mouseUp(with: click)
        Bench.settle(window)
        let second = opened.split(separator: "\n").prefix(7).reduce(0) { $0 + $1.utf16.count + 1 }
        #expect(code.selectedRange() == NSRange(location: second, length: 0))
        #expect(code.string == opened)
    }

    @Test("The tag after the folder reads the input's tag, and none shows without one")
    func tag() throws {
        let window = Bench.window(with: FlippedView(), size: NSSize(width: 1400, height: 600))
        defer { window.close() }
        let dialog = MergeEditor.show(Self.disk, in: window, onApply: { _ in }, onCancel: {})
        Bench.settle(window)
        let tag = try #require(labels("changed on disk", in: dialog).first)
        #expect(tag.frame.width > 0)
        let folder = try #require(labels("daemon", in: dialog).first)
        #expect(folder.convert(folder.bounds, to: nil).maxX < tag.convert(tag.bounds, to: nil).minX)
        dialog.close()
        let plain = MergeEditor.show(Self.input, in: window, onApply: { _ in }, onCancel: {})
        Bench.settle(window)
        #expect(labels("changed on disk", in: plain).isEmpty)
        #expect(labels("synced file", in: plain).isEmpty)
    }

    @Test("The agent's mark stands before its name over the column, in the agent's colour; a side without one has none")
    func agentMark() throws {
        let window = Bench.window(with: FlippedView(), size: NSSize(width: 1400, height: 600))
        defer { window.close() }
        let dialog = MergeEditor.show(Self.disk, in: window, onApply: { _ in }, onCancel: {})
        Bench.settle(window)
        let agent = AgentKind.claude
        let marks = labels(agent.mark, in: dialog)
        try #require(marks.count == 1)
        let mark = marks[0]
        #expect(mark.color == agent.markColor)
        let name = try #require(labels(agent.name, in: dialog).first)
        let markFrame = mark.convert(mark.bounds, to: nil)
        let nameFrame = name.convert(name.bounds, to: nil)
        #expect(markFrame.maxX <= nameFrame.minX)
        #expect(abs(markFrame.midY - nameFrame.midY) < 2)
        // Over the right column: past the result's title.
        let result = try #require(labels("Result", in: dialog).first)
        #expect(markFrame.minX > result.convert(result.bounds, to: nil).maxX)
    }
}
