import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// Merge… on a file where main put 100 lines in near the top: while the wheel takes the rows past them, the left
/// column scrolls and the Result and the right column wait; under them the three columns' lines meet again, and ⇟
/// in the Result moves its rows by a page.
enum MergeInsertionScrollScenario {
    static let file = "lines.txt"
    static let base = (0..<120).map { "line \($0)" }
    /// Where main puts its lines in, and how many.
    static let insertionAt = 5
    static let inserted = (0..<100).map { "inserted \($0)" }
    /// Lines main changes under the insertion, and the one the topic changes.
    static let mainChanged = [40, 44]
    static let topicChanged = 47
    /// The line both change: the conflict that makes git stop.
    static let conflictLine = 1
    /// How far the wheel scrolls while the insertion passes.
    static let wheelStep: CGFloat = 400

    static var mainLines: [String] {
        var lines = base
        lines[conflictLine] = "main \(conflictLine)"
        for line in mainChanged { lines[line] = "main \(line)" }
        lines.insert(contentsOf: inserted, at: insertionAt)
        return lines
    }

    static var topicLines: [String] {
        var lines = base
        lines[conflictLine] = "topic \(conflictLine)"
        lines[topicChanged] = "topic \(topicChanged)"
        return lines
    }

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/MergeEditor.swift",
            "Sources/DrakkarUI/Files/MergeEditorLayout.swift",
            "Sources/DrakkarUI/Files/MergeControls.swift",
            "Sources/DrakkarUI/Files/CodeTextView.swift",
            "Sources/DrakkarState/Files/MergeEditorModel.swift"
        ),
        summary:
            "Merge… on a file with 100 lines put in on the left: the wheel past them scrolls the left column while "
            + "the Result and the right column wait, under them the columns' lines meet, ⇟ moves the Result a page"
    ) { s in
        let repo = try await s.prepare("Make shop with \(file); main puts 100 lines in, both change line 2") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add \(file)", writing: [file: text(base)], in: repo)
            _ = try await s.disk.git(["switch", "-q", "-c", "topic"], in: repo)
            try await s.disk.commit("Topic lines", writing: [file: text(topicLines)], in: repo)
            _ = try await s.disk.git(["switch", "-q", "main"], in: repo)
            try await s.disk.commit("Main lines", writing: [file: text(mainLines)], in: repo)
            return repo
        }
        try await s.prepare("Start git merge topic on main; it stops on \(file)") {
            try await s.disk.stopOnConflict(["merge", "topic"], leaving: "MERGE_HEAD", in: repo)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let title = "Merge \(file)"

        try await s.step("Press ⌘5 (Files)") {
            try s.user.press("5", .command, in: window)
        } expect: {
            try s.check(project.mode == .files, "the Files mode", got: "\(project.mode)")
            _ = try treeRow(in: window, s: s)
        }

        try await s.step("Click \(file) in the tree") {
            try s.user.press(try treeRow(in: window, s: s))
        } expect: {
            _ = try s.ui.button("Merge…", in: window)
        }

        try await s.step("Click Merge… over the file", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Merge…", in: window))
        } expect: {
            let editor = try s.ui.requireDialog(title, in: window)
            _ = try control("Expand unchanged", in: editor, s: s)
            let rows = try Rows(in: editor, s: s)
            try s.check(window.firstResponder === rows.code, "the keyboard in the Result", got: "elsewhere")
        }

        try await s.step("Click Expand unchanged") {
            let editor = try s.ui.requireDialog(title, in: window)
            try s.user.press(try control("Expand unchanged", in: editor, s: s))
        } expect: {
            let editor = try s.ui.requireDialog(title, in: window)
            _ = try control("Collapse unchanged", in: editor, s: s)
            let rows = try Rows(in: editor, s: s)
            try ScenarioCheckFailure.requireEqual(rows.axis, 0, "the rows scrolled")
            try ScenarioCheckFailure.requireEqual(rows.resultOffset, 0, "the Result's rows scrolled")
        }

        try await s.step("Scroll the rows down 200 points, the insertion at the quarter line") {
            let rows = try Rows(in: try s.ui.requireDialog(title, in: window), s: s)
            try s.user.scroll(at: rows.middle, by: NSSize(width: 0, height: 200), in: window)
        } expect: {
            let rows = try Rows(in: try s.ui.requireDialog(title, in: window), s: s)
            try ScenarioCheckFailure.requireEqual(rows.axis, 200, "the rows scrolled")
            try s.check(rows.resultOffset < 200, "the Result scrolled less than the rows", got: "\(rows.resultOffset)")
        }

        var before: Place?
        try await s.step("Scroll the rows down \(Int(wheelStep)) points more, over the insertion") {
            let rows = try Rows(in: try s.ui.requireDialog(title, in: window), s: s)
            let left = try rows.take(.left, s: s)
            let right = try rows.take(.right, s: s)
            before = Place(
                axis: rows.axis,
                result: rows.resultOffset,
                left: left[0],
                right: rows.onScreen(right[0]).minY
            )
            try s.user.scroll(at: rows.middle, by: NSSize(width: 0, height: wheelStep), in: window)
        } expect: {
            let rows = try Rows(in: try s.ui.requireDialog(title, in: window), s: s)
            let start = try s.found(before, "where the rows were")
            try ScenarioCheckFailure.requireEqual(rows.axis, start.axis + wheelStep, "the rows scrolled")
            try ScenarioCheckFailure.requireEqual(rows.resultOffset, start.result, "the Result's rows scrolled")
            // The left column rides on the rows: its buttons keep their place on them, and so move on screen.
            try ScenarioCheckFailure.requireEqual(
                try rows.take(.left, s: s)[0],
                start.left,
                "the left take of line \(mainChanged[0] + 1) on the rows"
            )
            try ScenarioCheckFailure.requireEqual(
                rows.onScreen(try rows.take(.right, s: s)[0]).minY,
                start.right,
                "the right take of line \(topicChanged + 1) on screen"
            )
        }
        await s.shot("merge-insertion-passing", of: window)

        try await s.step("Scroll the rows down past the insertion") {
            let rows = try Rows(in: try s.ui.requireDialog(title, in: window), s: s)
            let take = try rows.take(.left, s: s)[0]
            let down = take.minY - rows.visible.minY - rows.visible.height / 3
            try s.user.scroll(at: rows.middle, by: NSSize(width: 0, height: down.rounded()), in: window)
        } expect: {
            let rows = try Rows(in: try s.ui.requireDialog(title, in: window), s: s)
            let left = try rows.take(.left, s: s)
            let right = try rows.take(.right, s: s)
            let pairs = zip(mainChanged, left).map { ($0, $1, "left") } + [(topicChanged, right[0], "right")]
            for (line, take, side) in pairs {
                let what = "the \(side) take of line \(line + 1)"
                try s.check(rows.visible.contains(take), "\(what) on screen", got: NSStringFromRect(take))
                let row = try rows.resultRow(of: line, s: s)
                try s.check(
                    abs(take.midY - row.midY) < 1,
                    "\(what) beside the Result's line \(line + 1)",
                    got: "\(take.midY - row.midY) points off"
                )
            }
        }
        await s.shot("merge-insertion-past", of: window)

        try await s.step("Scroll the rows up to the top") {
            let rows = try Rows(in: try s.ui.requireDialog(title, in: window), s: s)
            try s.user.scroll(at: rows.middle, by: NSSize(width: 0, height: -(rows.axis + 1_000)), in: window)
        } expect: {
            let rows = try Rows(in: try s.ui.requireDialog(title, in: window), s: s)
            try ScenarioCheckFailure.requireEqual(rows.axis, 0, "the rows scrolled")
            try ScenarioCheckFailure.requireEqual(rows.resultOffset, 0, "the Result's rows scrolled")
        }

        var page: CGFloat = 0
        try await s.step("Press ⇟ in the Result") {
            let rows = try Rows(in: try s.ui.requireDialog(title, in: window), s: s)
            page = rows.page
            s.user.pressInFocus(String(FunctionKey.pageDown), [], in: window)
        } expect: {
            let rows = try Rows(in: try s.ui.requireDialog(title, in: window), s: s)
            try s.check(page > 0, "a page of the Result's rows", got: "\(page)")
            try s.check(
                abs(rows.resultOffset - page) < 1,
                "the Result's rows \(Int(page)) points down",
                got: "\(rows.resultOffset)"
            )
        }
        await s.shot("merge-insertion-page", of: window)

        try await s.step("Click Cancel") {
            let editor = try s.ui.requireDialog(title, in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: editor))
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "Merge… closed", got: "still open")
        }
    }

    /// Where the rows stood before a scroll: how far they and the Result's were scrolled, the left take under the
    /// insertion on the rows, and the right one's top on screen.
    private struct Place {
        let axis: CGFloat
        let result: CGFloat
        let left: NSRect
        let right: CGFloat
    }

    /// The file's contents made of `lines`.
    private static func text(_ lines: [String]) -> String {
        lines.joined(separator: "\n") + "\n"
    }

    /// The tree row of the file, whatever status follows its name.
    private static func treeRow(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let row = s.ui.treeRows(in: window).first { $0.accessibilityLabel()?.hasPrefix(file) == true }
        return try s.found(row, "a tree row \(file)", got: s.ui.treeRowNames(in: window).joined(separator: " | "))
    }

    /// The control VoiceOver calls `label` in Merge…, such as Expand unchanged in its toolbar.
    private static func control(_ label: String, in editor: NSView, s: ScenarioContext) throws -> NSControl {
        let found = UIProbe.subtree(editor).compactMap { $0 as? NSControl }.first { view in
            UIProbe.isOnScreen(view) && view.accessibilityLabel() == label
        }
        let labels = UIProbe.subtree(editor).compactMap { $0 as? NSControl }.compactMap { $0.accessibilityLabel() }
        return try s.found(found, "“\(label)” in Merge…", got: labels.joined(separator: " | "))
    }

    /// The rows of Merge…: the scrolled document and the Result's code view in it.
    @MainActor
    private struct Rows {
        enum Gutter {
            case left
            case right
        }

        let canvas: NSView
        let code: NSTextView

        init(in editor: NSView, s: ScenarioContext) throws {
            let code = UIProbe.subtree(editor).compactMap { $0 as? NSTextView }.first(where: \.isEditable)
            self.code = try s.found(code, "the Result column")
            canvas = try s.found(self.code.enclosingScrollView?.documentView, "the rows of Merge…")
        }

        /// The rows on screen, in the canvas.
        var visible: NSRect { canvas.visibleRect }

        /// How far the rows are scrolled down.
        var axis: CGFloat { visible.minY }

        /// How far the Result's own rows are scrolled down.
        var resultOffset: CGFloat { code.visibleRect.minY }

        /// One step of ⇟ in the Result: its rows on screen less the scroll view's overlap of pages.
        var page: CGFloat { code.visibleRect.height - (code.enclosingScrollView?.verticalPageScroll ?? 0) }

        /// The middle of the rows on screen, in the window.
        var middle: NSPoint {
            canvas.convert(NSPoint(x: visible.midX, y: visible.midY), to: nil)
        }

        /// `rect` of the canvas from the top of the rows on screen.
        func onScreen(_ rect: NSRect) -> NSRect {
            rect.offsetBy(dx: 0, dy: -visible.minY)
        }

        /// The gutter's Accept into Result buttons of the changes under the insertion, top to bottom, in the canvas.
        func take(_ gutter: Gutter, s: ScenarioContext) throws -> [NSRect] {
            let column = try s.found(code.superview, "the Result's column")
            let result = column.convert(column.bounds, to: canvas)
            let frames = UIProbe.subtree(canvas).compactMap { view -> NSRect? in
                guard let control = view as? NSControl, control.accessibilityLabel() == "Accept into Result" else {
                    return nil
                }
                let frame = control.convert(control.bounds, to: canvas)
                let inGutter = gutter == .left ? frame.midX < result.minX : frame.midX > result.maxX
                return inGutter ? frame : nil
            }
            // The left gutter also takes the conflict and the insertion above; the right one the conflict.
            let under = gutter == .left ? mainChanged.count : 1
            try s.check(
                frames.count == under + (gutter == .left ? 2 : 1),
                "the \(gutter) gutter's takes",
                got: "\(frames.count)"
            )
            return Array(frames.sorted { $0.minY < $1.minY }.suffix(under))
        }

        /// The row of the Result's `line` (from 0), in the canvas.
        func resultRow(of line: Int, s: ScenarioContext) throws -> NSRect {
            let lines = code.string.components(separatedBy: "\n")
            try s.check(lines.count > line, "the Result's line \(line + 1)", got: "\(lines.count) lines")
            let start = lines.prefix(line).reduce(0) { $0 + ($1 as NSString).length + 1 }
            let screen = code.firstRect(forCharacterRange: NSRange(location: start, length: 1), actualRange: nil)
            let window = try s.found(code.window, "the window of Merge…")
            return canvas.convert(window.convertFromScreen(screen), from: nil)
        }
    }
}
