import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Merge editor: Resolve simple and its ×")
struct MergeResolveSimpleTests {
    private static let long = "let message = \"" + String(repeating: "a", count: 160) + "\""

    /// Two conflicts: `diff()` on row 2, its sides changing different words; `Way.merge` on row 6, the same one.
    ///
    /// A long unchanged line lets the code scroll sideways.
    private static func input(simple: Bool = true) -> MergeEditorInput {
        let base = ["let a = 1", "files = await diff()", "let b = 2", long, "let c = 3", "let way = Way.merge", "}"]
        var left = base
        var right = base
        if simple {
            left[1] = "files = await diff(ws)"
            right[1] = "files = try await diff()"
        }
        left[5] = "let way = lastWay"
        right[5] = "let way = prefs.way"
        return MergeEditorInput(
            path: "merge.swift",
            base: base.joined(separator: "\n"),
            left: left.joined(separator: "\n"),
            right: right.joined(separator: "\n"),
            leftSide: MergeEditorInput.Side(name: "main", role: "yours"),
            rightSide: MergeEditorInput.Side(name: "feature", role: "theirs")
        )
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private func controls(_ label: String, in view: NSView) -> [NSControl] {
        descendants(of: view).compactMap { $0 as? NSControl }.filter { $0.accessibilityLabel() == label }
    }

    /// The rows under the dialog's columns.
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

    /// Whether `color` is the purple of `merge-marker-merged`, not the blue, green or red of the other markers and
    /// fills.
    private func isPurple(_ color: NSColor) -> Bool {
        color.blueComponent - color.greenComponent > 0.08 && color.redComponent - color.greenComponent > 0.05
    }

    @Test("Resolve simple joins the words into Result, marked purple, × at the column's right; × undoes it")
    func joinAndUndo() throws {
        let window = Bench.window(with: FlippedView(), size: NSSize(width: 1400, height: 600))
        defer { window.close() }
        let dialog = MergeEditor.show(Self.input(), in: window, onApply: { _ in }, onCancel: {})
        Bench.settle(window)
        let canvas = try canvas(of: dialog)
        let code = try #require(descendants(of: canvas).compactMap { $0 as? CodeTextView }.first)
        let resolve = try #require(controls("Resolve simple", in: dialog).first)
        #expect(resolve.isEnabled)
        #expect(controls("Undo Resolve simple", in: dialog).isEmpty)

        #expect(resolve.accessibilityPerformPress())
        Bench.settle(window)
        #expect(code.string.contains("files = try await diff(ws)"))
        #expect(code.string.contains("let way = Way.merge"))
        #expect(!resolve.isEnabled)
        let columns = MergeEditorColumns(width: canvas.bounds.width, maxNumber: 7)
        let rowTop = MergeEditorMetrics.bodyPadding + MergeEditorMetrics.row
        let strip = try #require(columns.gutter(.left).markerStrip)
        let marker = NSPoint(x: strip.lowerBound + 4.5, y: rowTop + MergeEditorMetrics.row / 2)
        #expect(isPurple(try color(of: canvas, at: marker)))
        let undo = try #require(controls("Undo Resolve simple", in: dialog).first)
        #expect(undo.toolTip == "Undo Resolve simple")
        let frame = undo.convert(undo.bounds, to: canvas)
        #expect(frame.maxX == columns.codeX(.result) + columns.codeWidth(.result) - MergeEditorMetrics.undoInset)
        #expect(frame.minY == rowTop + (MergeEditorMetrics.row - MergeEditorMetrics.glyphButton) / 2)

        // The code scrolled sideways moves under ×, which stays.
        let inWindow = undo.convert(undo.bounds, to: nil)
        let wheel = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -40, wheel3: 0)
        )
        canvas.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        Bench.settle(window)
        #expect(code.convert(NSPoint.zero, to: canvas).x < columns.codeX(.result))
        #expect(undo.convert(undo.bounds, to: nil) == inWindow)

        #expect(undo.accessibilityPerformPress())
        Bench.settle(window)
        #expect(code.string.contains("files = await diff()"))
        #expect(!code.string.contains("diff(ws)"))
        #expect(resolve.isEnabled)
        #expect(controls("Undo Resolve simple", in: dialog).isEmpty)
        #expect(!isPurple(try color(of: canvas, at: marker)))
    }

    @Test("With no conflict whose sides changed different words, Resolve simple is off")
    func offWithoutSimple() throws {
        let window = Bench.window(with: FlippedView(), size: NSSize(width: 1400, height: 600))
        defer { window.close() }
        let dialog = MergeEditor.show(Self.input(simple: false), in: window, onApply: { _ in }, onCancel: {})
        Bench.settle(window)
        let resolve = try #require(controls("Resolve simple", in: dialog).first)
        #expect(!resolve.isEnabled)
        #expect(!resolve.accessibilityPerformPress())
    }
}
