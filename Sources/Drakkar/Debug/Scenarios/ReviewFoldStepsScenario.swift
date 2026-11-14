#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Review of a file changed in three places, 120 unchanged lines between the first two and 7 between the last two.
///
/// The long run folds to `↓ 40 ┈ 120 unchanged lines ┈ ↑ 40`, the short one to `7 unchanged lines · ↵ expands`. The
/// mouse over the left of the long strip lights that step; a click there opens 40 lines.
enum ReviewFoldStepsScenario {
    static let file = "steps.txt"
    static let committed = (1...150).map { "line \($0)" }
    /// Lines 2, 129 and 143 changed: hunks of three lines' context leave 120 lines between the first two, 7
    /// between the last two.
    static let edited = committed.enumerated().map {
        [1, 128, 142].contains($0.offset) ? "\($0.element) edited" : $0.element
    }
    static let long = 120
    static let short = 7

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Diff/DiffFoldStrip.swift",
            "Sources/DrakkarUI/Diff/DiffRows.swift",
            "Sources/DrakkarUI/Diff/DiffContentView.swift"
        ),
        summary:
            "Review folds 120 unchanged lines to ↓ 40 ┈ 120 unchanged lines ┈ ↑ 40 and 7 to 7 unchanged lines · ↵ expands; "
            + "the mouse over the left of the long strip lights its step, a click there opens 40 lines"
    ) { s in
        let repo = try await s.prepare("Make shop with \(file), then change three of its lines, uncommitted") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add \(file)", writing: [file: text(committed)], in: repo)
            try s.disk.write(text(edited), to: file, in: repo)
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
            let longFold = try fold(hiding: long, in: diff, s: s)
            try ScenarioCheckFailure.requireEqual(longFold.steps, [.above, .below], "the steps of the long strip")
            try ScenarioCheckFailure.requireEqual(longFold.label, "\(long) unchanged lines", "the long strip's words")
            let shortFold = try fold(hiding: short, in: diff, s: s)
            try ScenarioCheckFailure.requireEqual(
                shortFold.label,
                "\(short) unchanged lines · ↵ expands",
                "the short strip's words"
            )
        }
        await s.shot("review-folds", of: window)

        try await s.step("Move the mouse over the left of the long strip") {
            try s.user.hover(at: try stepPoint(hiding: long, in: try s.ui.diffView(in: window), s: s), in: window)
        } expect: {
            _ = try fold(hiding: long, in: try s.ui.diffView(in: window), s: s)
        }
        await s.shot("review-fold-step-hover", of: window)

        try await s.step("Click there") {
            try s.user.click(at: try stepPoint(hiding: long, in: try s.ui.diffView(in: window), s: s), in: window)
        } expect: {
            let diff = try s.ui.diffView(in: window)
            let opened = DiffRowBuilder.expansionStep
            _ = try fold(hiding: long - opened, in: diff, s: s)
            let shown = diff.rows.compactMap { $0.line?.text }
            try s.check(
                shown.contains("line 45"),
                "40 lines opened under the first change",
                got: "\(shown.count) lines"
            )
        }
        await s.shot("review-fold-step-opened", of: window)
    }

    private static func text(_ lines: [String]) -> String {
        lines.joined(separator: "\n") + "\n"
    }

    /// The fold of `diff` hiding `count` lines.
    @MainActor
    private static func fold(hiding count: Int, in diff: DiffView, s: ScenarioContext) throws -> DiffFold {
        let folds = diff.rows.compactMap { row -> DiffFold? in
            if case .fold(let fold) = row { return fold }
            return nil
        }
        return try s.found(
            folds.first { $0.hiddenCount == count },
            "a strip of \(count) unchanged lines",
            got: folds.map { "\($0.hiddenCount)" }.joined(separator: ", ")
        )
    }

    /// A point on the left of the strip hiding `count` lines, where its upper step lies, in the window.
    @MainActor
    private static func stepPoint(hiding count: Int, in diff: DiffView, s: ScenarioContext) throws -> NSPoint {
        let index = try s.found(
            diff.rows.firstIndex { row in
                if case .fold(let fold) = row { return fold.hiddenCount == count }
                return false
            },
            "the row of the strip"
        )
        let metrics = DiffMetrics()
        let top = diff.rows[..<index].reduce(metrics.topPadding) { y, row in
            if case .fold = row { return y + metrics.foldHeight }
            return y + metrics.rowHeight
        }
        let scroll = try ReviewWideLineScenario.scrollView(of: diff)
        let document = try s.found(scroll.documentView, "the diff's rows")
        let point = NSPoint(x: scroll.contentView.bounds.minX + 120, y: top + metrics.foldHeight / 2)
        return document.convert(point, to: nil)
    }
}
#endif
