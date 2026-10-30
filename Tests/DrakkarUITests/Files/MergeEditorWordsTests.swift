import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Merge editor: changed words inside the lines")
struct MergeEditorWordsTests {
    /// Every view under `view`, depth first.
    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The colour drawn at `point` of `view`.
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

    @Test("A waiting conflict marks its changed words in all three columns; each side's go once it is settled")
    func conflictWords() throws {
        let host = FlippedView()
        let window = Bench.window(with: host, size: NSSize(width: 1400, height: 600))
        defer { window.close() }
        let input = MergeEditorInput(
            path: "total.swift",
            base: "let a = 1\nlet value = 100 + count\nlet b = 2",
            left: "let a = 1\nlet value = 200 + count\nlet b = 2",
            right: "let a = 1\nlet value = 100 + total\nlet b = 2",
            leftSide: MergeEditorInput.Side(name: "main", role: "yours"),
            rightSide: MergeEditorInput.Side(name: "feature", role: "theirs")
        )
        let dialog = MergeEditor.show(input, in: window, onApply: { _ in }, onCancel: {})
        Bench.settle(window)
        let scroll = try #require(
            descendants(of: dialog).compactMap { $0 as? NSScrollView }.last { scroll in
                !(scroll.documentView.map { descendants(of: $0).contains { $0 is NSScrollView } } ?? true)
            }
        )
        let canvas = try #require(scroll.documentView)
        // Points of the conflict's row under the baseline, where the letters and digits leave the mark bare: in
        // the middle of a changed word, and on the band past the end of the text.
        let font = FilesFonts.code
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        let rowTop = MergeEditorMetrics.bodyPadding + MergeEditorMetrics.row
        let y = rowTop + CodeTextView.centredBaseline - font.descender / 2
        let columns = MergeEditorColumns(width: canvas.bounds.width, maxNumber: 3)
        let points: [(word: NSPoint, band: NSPoint)] = [
            (.left, 13.5), (.result, 13.5), (.right, 20.5),
        ].map { column, character in
            let code = columns.codeX(column) + MergeEditorMetrics.codePadding
            return (NSPoint(x: code + character * advance, y: y), NSPoint(x: code + 40 * advance, y: y))
        }
        // 200 | 100 | total: a stronger red over the conflict's red rows.
        for point in points {
            let word = try color(of: canvas, at: point.word)
            let band = try color(of: canvas, at: point.band)
            #expect(!isSame(word, band))
            #expect(band.redComponent - band.greenComponent > 0.08)
            #expect(word.redComponent - word.greenComponent > band.redComponent - band.greenComponent + 0.05)
            #expect(abs(word.greenComponent - word.blueComponent) < 0.04)
        }

        let take = try #require(
            descendants(of: dialog).compactMap { $0 as? NSControl }
                .filter { $0.accessibilityLabel() == "Accept into Result" }
                .min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        )
        #expect(take.accessibilityPerformPress())
        Bench.settle(window)
        // The left side taken: its words and the base's go, the right side still waits with its own.
        for point in points.prefix(2) {
            #expect(isSame(try color(of: canvas, at: point.word), try color(of: canvas, at: point.band)))
        }
        #expect(!isSame(try color(of: canvas, at: points[2].word), try color(of: canvas, at: points[2].band)))

        let ignore = try #require(
            descendants(of: dialog).compactMap { $0 as? NSControl }.first { $0.accessibilityLabel() == "Ignore" }
        )
        #expect(ignore.accessibilityPerformPress())
        Bench.settle(window)
        for point in points {
            #expect(isSame(try color(of: canvas, at: point.word), try color(of: canvas, at: point.band)))
        }
    }
}
