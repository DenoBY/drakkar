import AppKit
import DrakkarCore
import Foundation
import Testing

@testable import DrakkarUI

/// Times the Merge… editor on a file of 10,000 lines: opening it, a scroll step where the columns run together,
/// one through a 500-line insertion and one over many changes of different heights, and a key typed at the bottom.
///
/// Run with `DRAKKAR_BENCH=1 swift test --no-parallel --filter MergeEditorScrollBenchmarks`.
@MainActor
@Suite("Merge editor scroll benchmarks", .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_BENCH"] != nil))
struct MergeEditorScrollBenchmarks {
    /// 10,000 lines; the left side put 500 lines in after line 2,000, both sides change a line in every 40 of the
    /// last 6,000, every fifth time the left one two lines for the right's one.
    private static func input() -> MergeEditorInput {
        let base = (0..<10_000).map { "    let value\($0) = compute(\($0), scale: 2) // line \($0)" }
        var left = base
        var right = base
        for line in stride(from: 4_000, to: 10_000, by: 40) {
            left[line] = "    let value\(line) = compute(\(line), scale: 3) // left"
            right[line + 20] = "    let value\(line + 20) = compute(\(line + 20), scale: 4) // right"
        }
        for line in stride(from: 9_800, through: 4_000, by: -200) {
            left.insert("    // a second line on the left", at: line + 1)
        }
        left.insert(contentsOf: (0..<500).map { "    let inserted\($0) = \($0)" }, at: 2_000)
        return MergeEditorInput(
            path: "values.swift",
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

    @Test("10,000 lines: open, scroll together, through an insertion, over changes, type at the bottom")
    func scrolling() async throws {
        let window = Bench.window(with: FlippedView(), size: NSSize(width: 1400, height: 900))
        defer { window.close() }
        var dialog: DialogView?
        let input = Self.input()
        await Bench.once("Merge… open 10k lines") {
            dialog = MergeEditor.show(input, in: window, onApply: { _ in }, onCancel: {})
            Bench.settle(window)
        }
        let editor = try #require(dialog)
        let unfold = try #require(
            descendants(of: editor).compactMap { $0 as? ChromeButton }
                .first { $0.accessibilityLabel() == "Expand unchanged" }
        )
        await Bench.once("Merge… expand unchanged 10k lines") {
            _ = unfold.accessibilityPerformPress()
            Bench.settle(window)
        }
        let scroll = try #require(
            descendants(of: editor).compactMap { $0 as? NSScrollView }.last { scroll in
                !(scroll.documentView.map { descendants(of: $0).contains { $0 is NSScrollView } } ?? true)
            }
        )
        let code = try #require(descendants(of: editor).compactMap { $0 as? CodeTextView }.first)
        let row = MergeEditorMetrics.row
        func move(to y: CGFloat) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            Bench.settle(window)
        }
        // Each run starts where it scrolls from: the jump there is no step.
        for (label, start, steps) in [
            ("columns together", 200 * row, 200),
            ("through the insertion", 1_990 * row, 200),
            ("over changes", 6_000 * row, 400),
        ] {
            move(to: start - 40)
            Bench.measure("Merge… scroll step, \(label)", steps: steps) { step in
                move(to: start + CGFloat(step) * 40)
            }
        }
        window.makeFirstResponder(code)
        code.setSelectedRange(NSRange(location: (code.string as NSString).length, length: 0))
        Bench.measure("Merge… key typed at the bottom", steps: 50) { _ in
            code.insertText("x", replacementRange: code.selectedRange())
            Bench.settle(window)
        }
    }
}
