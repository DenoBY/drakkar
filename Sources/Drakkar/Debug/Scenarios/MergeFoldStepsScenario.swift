#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// Merge… on a file with 108 unchanged lines between a conflict and a change, and 11 after the change.
///
/// The long run folds to a strip of 100 lines with a step on each side: `↓ 40` opens 40 lines under the conflict
/// in all three columns, a click on the words opens the rest. The short run's strip of 7 has no steps and opens
/// whole.
enum MergeFoldStepsScenario {
    static let file = "steps.swift"
    static let base =
        ["func run() {", "    begin()", "    let mode = 1"] + (1...108).map { "    step(\($0))" } + ["    let end = 0"]
        + (109...118).map { "    step(\($0))" } + ["}"]
    /// The lines one step opens.
    static let step = 40

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/MergeEditor.swift",
            "Sources/DrakkarUI/Files/MergeEditorBody.swift",
            "Sources/DrakkarUI/Files/MergeEditorCanvas.swift",
            "Sources/DrakkarUI/Files/MergeEditorCanvas+Drawing.swift",
            "Sources/DrakkarUI/Files/MergeEditorToolbar.swift",
            "Sources/DrakkarUI/Files/MergeEditorHeader.swift",
            "Sources/DrakkarState/Files/MergeEditorModel+Ribbons.swift",
            "Sources/DrakkarState/Files/SharedEnds.swift",
            "Sources/DrakkarUI/Files/MergeEditorLayout.swift",
            "Sources/DrakkarUI/Diff/DiffFoldStrip.swift",
            "Sources/DrakkarUI/Diff/DiffRows.swift",
            "Sources/DrakkarState/Files/MergeEditorModel.swift",
            "Sources/DrakkarState/Files/UnchangedFold.swift"
        ),
        summary:
            "Merge… with 100 and 7 unchanged lines folded: ↓ 40 opens 40 lines in all three columns, the words open "
            + "the rest, the strip of 7 opens whole"
    ) { s in
        let repo = try await s.prepare("Make shop with \(file); topic and main change its mode, topic its end too") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add \(file)", writing: [file: text(base)], in: repo)
            _ = try await s.disk.git(["switch", "-q", "-c", "topic"], in: repo)
            try await s.disk.commit("Mode 3, end 1", writing: [file: text(edited(mode: "3", end: "1"))], in: repo)
            _ = try await s.disk.git(["switch", "-q", "main"], in: repo)
            try await s.disk.commit("Mode 2", writing: [file: text(edited(mode: "2", end: "0"))], in: repo)
            return repo
        }
        try await s.prepare("Start git merge topic on main; it stops on \(file)") {
            try await s.disk.stopOnConflict(["merge", "topic"], leaving: "MERGE_HEAD", in: repo)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let result = base.joined(separator: "\n")
        let hidden = base.count - 3 - 1 - 11 - 2 * 4

        var tops: [CGFloat] = []
        try await s.openMerge(of: file, project: project, in: window) { editor in
            _ = try s.ui.label("2 changes · 1 conflict", in: window, inside: editor)
            let long = try strips(hiding: hidden, in: editor)
            _ = try strips(hiding: 7, in: editor)
            try UIProbe.requireWhole(long[1], "the Result's strip of \(hidden) lines")
            tops = long.map(\.frame.minY)
        }
        await s.shot("merge-fold-steps", of: window)

        try await s.step("Move the mouse over ↓ 40 of the Result's long strip") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.hover(at: stepPoint(of: try strips(hiding: hidden, in: editor)[1]), in: window)
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            _ = try strips(hiding: hidden, in: editor)
        }
        await s.shot("merge-fold-step-hover", of: window)

        try await s.step("Click ↓ 40 of the Result's long strip") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.click(at: stepPoint(of: try strips(hiding: hidden, in: editor)[1]), in: window)
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            let long = try strips(hiding: hidden - step, in: editor)
            let row = try rowHeight(in: editor, s: s)
            let moved = zip(long, tops).map { $0.frame.minY - $1 }
            try s.check(
                moved.allSatisfy { $0 == CGFloat(step) * row },
                "each column's strip \(step) rows of \(row) points lower",
                got: moved.map { "\($0)" }.joined(separator: ", ")
            )
            try ScenarioCheckFailure.requireEqual(try s.ui.mergeResult(in: editor), result, "the Result")
        }

        try await s.step("Scroll down to the long strip") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try scroll(to: try strips(hiding: hidden - step, in: editor)[1], s: s, in: window)
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try UIProbe.requireWhole(try strips(hiding: hidden - step, in: editor)[1], "the Result's long strip")
        }
        await s.shot("merge-fold-step-opened", of: window)

        try await s.step("Click the words of the long strip") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            let strip = try strips(hiding: hidden - step, in: editor)[1]
            try s.user.click(
                at: strip.convert(NSPoint(x: strip.bounds.midX, y: strip.bounds.midY), to: nil),
                in: window
            )
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.check(
                foldStrips(in: editor).map { $0.accessibilityLabel() ?? "" } == Array(repeating: label(7), count: 3),
                "only the three strips of 7 lines left",
                got: foldStrips(in: editor).compactMap { $0.accessibilityLabel() }.joined(separator: " | ")
            )
            // The strips are made anew and placed on the next layout pass.
            let short = try strips(hiding: 7, in: editor)[1]
            try s.check(!short.frame.isEmpty, "the strip of 7 lines placed", got: NSStringFromRect(short.frame))
            try ScenarioCheckFailure.requireEqual(try s.ui.mergeResult(in: editor), result, "the Result")
        }

        try await s.step("Scroll down to the strip of 7 lines") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try scroll(to: try strips(hiding: 7, in: editor)[1], s: s, in: window)
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try UIProbe.requireWhole(try strips(hiding: 7, in: editor)[1], "the Result's strip of 7 lines")
        }
        await s.shot("merge-fold-short", of: window)

        try await s.step("Click the strip of 7 lines left of its words, where a long strip has a step") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.click(at: stepPoint(of: try strips(hiding: 7, in: editor)[1]), in: window)
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.check(
                foldStrips(in: editor).isEmpty,
                "no strips left",
                got: foldStrips(in: editor).compactMap { $0.accessibilityLabel() }.joined(separator: " | ")
            )
        }

        try await s.step("Click Cancel") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: editor))
        } expect: {
            try s.check(s.ui.dialog("Merge \(file)", in: window) == nil, "Merge… closed", got: "still open")
        }
    }

    /// The base with the mode and end lines set.
    private static func edited(mode: String, end: String) -> [String] {
        base.map { line in
            switch line {
            case "    let mode = 1": "    let mode = \(mode)"
            case "    let end = 0": "    let end = \(end)"
            default: line
            }
        }
    }

    /// The file's contents made of `lines`.
    private static func text(_ lines: [String]) -> String {
        lines.joined(separator: "\n") + "\n"
    }

    /// What VoiceOver calls a strip that hides `count` lines.
    private static func label(_ count: Int) -> String {
        "Show \(count) unchanged lines"
    }

    /// The strips of folded lines in Merge…, the Result's and the sides' alike, from the left column to the right.
    @MainActor
    private static func foldStrips(in editor: NSView) -> [NSView] {
        UIProbe.subtree(editor)
            .filter { $0.accessibilityLabel()?.hasSuffix(" unchanged lines") == true }
            .sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    /// The three strips of the run that hides `count` lines: the left column's, the Result's, the right column's.
    @MainActor
    private static func strips(hiding count: Int, in editor: NSView) throws(ScenarioCheckFailure) -> [NSView] {
        let all = foldStrips(in: editor)
        let found = all.filter { $0.accessibilityLabel() == label(count) }
        guard found.count == 3 else {
            throw ScenarioCheckFailure(
                expected: "three strips “\(label(count))”",
                actual: all.compactMap { $0.accessibilityLabel() }.joined(separator: " | ")
            )
        }
        return found
    }

    /// A point of `strip`, in the window, left of its words: on `↓ 40` and its dashes when it has steps.
    @MainActor
    private static func stepPoint(of strip: NSView) -> NSPoint {
        strip.convert(NSPoint(x: strip.bounds.minX + 12, y: strip.bounds.midY), to: nil)
    }

    /// The height of a row: how far the Result's second line starts below its first.
    @MainActor
    private static func rowHeight(in editor: NSView, s: ScenarioContext) throws -> CGFloat {
        let code = UIProbe.subtree(editor).compactMap { $0 as? NSTextView }.first(where: \.isEditable)
        let result = try s.found(code, "the Result column")
        let second = (result.string as NSString).range(of: "\n").location + 1
        let first = result.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
        let next = result.firstRect(forCharacterRange: NSRange(location: second, length: 1), actualRange: nil)
        // Screen points grow up.
        return first.minY - next.minY
    }

    /// Turns the wheel over the rows until `strip` stands in the middle of them.
    @MainActor
    private static func scroll(to strip: NSView, s: ScenarioContext, in window: NSWindow) throws {
        let rows = try s.found(strip.enclosingScrollView?.documentView, "the rows of Merge…")
        let visible = rows.visibleRect
        let middle = rows.convert(NSPoint(x: visible.midX, y: visible.midY), to: nil)
        let delta = strip.convert(strip.bounds, to: rows).midY - visible.midY
        try s.user.scroll(at: middle, by: NSSize(width: 0, height: delta), in: window)
    }
}
#endif
