#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// Review of a change that made one line too long for the diff: scrolled sideways to the line's end,
/// the line numbers stay at the left edge, a click on one opens its note editor there, across the part
/// of the diff on screen.
enum ReviewWideLineScenario {
    static let file = "wide.txt"
    static let committed = "alpha\nbeta\ngamma\n"
    static let wideLine = "beta(" + String(repeating: "argument, ", count: 60) + "FARRIGHTMARKER)"
    static let edited = "alpha\n\(wideLine)\ngamma\n"
    /// How far the wheel scrolls: well past what a 1440-point window shows of the line.
    static let scrollBy: CGFloat = 2_000

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths("Sources/DrakkarUI/Diff/", "Sources/DrakkarUI/Review/ReviewNoteViews.swift"),
        summary: "A too-long line scrolled sideways: line numbers stay put, a click on one opens its note at the left"
    ) { s in
        let repo = try await s.prepare("Make shop with \(file), then make its second line too long, uncommitted") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add \(file)", writing: [file: committed], in: repo)
            try s.disk.write(edited, to: file, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)

        try await s.step("Press ⌘4 (Review)") {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            _ = try s.ui.changedFileRow(file, in: window)
        }

        try await s.step("Click \(file) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(file, in: window))
        } expect: {
            let diff = try s.ui.diffView(in: window)
            let shown = try s.found(diff.document, "a file in the diff")
            try ScenarioCheckFailure.requireEqual(shown.diff.change.path, file, "the file in the diff")
            try s.check(diff.rows.contains { $0.line?.text == wideLine }, "the long line in the diff", got: "not yet")
        }

        var scrolledX: CGFloat = 0
        try await s.step("Scroll the diff sideways towards the end of the long line") {
            let scroll = try Self.scrollView(of: try s.ui.diffView(in: window))
            let middle = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            try s.user.scroll(at: middle, by: NSSize(width: scrollBy, height: 0), in: window)
        } expect: {
            let clip = try Self.scrollView(of: try s.ui.diffView(in: window)).contentView
            scrolledX = clip.bounds.minX
            try s.check(scrolledX > 300, "the diff scrolled sideways", got: "scrolled \(scrolledX) points")
        }

        try await s.step("Click the line number of the long line, where the gutter stays") {
            let diff = try s.ui.diffView(in: window)
            let scroll = try Self.scrollView(of: diff)
            let document = try s.found(scroll.documentView, "the diff's rows")
            let y = try Self.middle(of: wideLine, in: diff)
            // Between the note dots and the sign: the old and new line numbers.
            let point = NSPoint(x: scroll.contentView.bounds.minX + 40, y: y)
            try s.user.click(at: document.convert(point, to: nil), in: window)
        } expect: {
            let diff = try s.ui.diffView(in: window)
            let scroll = try Self.scrollView(of: diff)
            let editor = try s.found(
                s.ui.views(in: window).lazy.compactMap { $0 as? NoteEditorView }.first,
                "the note editor"
            )
            let caption = s.ui.views(in: window).compactMap { $0 as? NSTextField }
                .first { $0.isDescendant(of: editor) && $0.stringValue.hasSuffix("line 2") }
            try s.check(caption != nil, "the note editor on line 2", got: "another line")
            let clip = scroll.contentView
            try s.check(
                clip.bounds.minX == scrolledX,
                "the diff still scrolled \(scrolledX) points",
                got: "\(clip.bounds.minX)"
            )
            let shown = editor.convert(editor.bounds, to: nil)
            let rows = clip.convert(clip.bounds, to: nil)
            // Clear of the scroller's strip at the edge.
            let room = rows.width - CGFloat(DesignTokens.Space.s12)
            try s.check(
                abs(shown.minX - rows.minX) < 1 && abs(shown.width - room) < 1,
                "the editor across the visible part clear of the scroller, \(rows.minX)…\(rows.maxX)",
                got: "\(shown.minX)…\(shown.maxX)"
            )
        }
        await s.shot("note-scrolled", of: window)
    }

    static func scrollView(of diff: DiffView) throws(ScenarioCheckFailure) -> NSScrollView {
        guard let scroll = diff.subviews.lazy.compactMap({ $0 as? NSScrollView }).first else {
            throw ScenarioCheckFailure(expected: "the diff's scroll view", actual: "none")
        }
        return scroll
    }

    /// The middle of the row showing `text`, in the diff's document: rows are a line high, folds taller.
    static func middle(of text: String, in diff: DiffView) throws(ScenarioCheckFailure) -> CGFloat {
        guard let index = diff.rows.firstIndex(where: { $0.line?.text == text }) else {
            throw ScenarioCheckFailure(expected: "a row with the long line", actual: "none")
        }
        let metrics = DiffMetrics()
        let above = diff.rows[..<index].reduce(metrics.topPadding) { y, row in
            if case .fold = row { return y + metrics.foldHeight }
            return y + metrics.rowHeight
        }
        return above + metrics.rowHeight / 2
    }
}
#endif
