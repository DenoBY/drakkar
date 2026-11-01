import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// Merge… on a conflict whose line is wider than a column: it opens with the caret and the code at the line's
/// start; the wheel sideways moves the code of the three columns while the line numbers stay.
enum MergeWideLineScenario {
    static let file = "way.swift"
    static let wideLine =
        "        let way = Way.merge(into: target, squash: prefs.squash, message: draft.message, timeout: 30)"
    static let base = "func merge() {\n\(wideLine)\n}\n"
    /// How far the wheel scrolls the code right, and then back.
    static let scrollBy: CGFloat = 40

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/MergeEditor.swift",
            "Sources/DrakkarUI/Files/MergeEditorLayout.swift",
            "Sources/DrakkarUI/Files/MergeControls.swift",
            "Sources/DrakkarState/Files/MergeEditorModel.swift"
        ),
        summary:
            "Merge… on a conflict wider than a column opens with the caret and the code at the line's start; the "
            + "wheel moves the code of the three columns sideways and back, the line numbers stay"
    ) { s in
        let repo = try await s.prepare("Make shop with \(file); topic and main change its long line apart") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add \(file)", writing: [file: base], in: repo)
            _ = try await s.disk.git(["switch", "-q", "-c", "topic"], in: repo)
            let topic = base.replacingOccurrences(of: "prefs.squash", with: "true")
            try await s.disk.commit("Squash always", writing: [file: topic], in: repo)
            _ = try await s.disk.git(["switch", "-q", "main"], in: repo)
            let main = base.replacingOccurrences(of: "timeout: 30", with: "timeout: 60")
            try await s.disk.commit("Wait longer", writing: [file: main], in: repo)
            return repo
        }
        try await s.prepare("Start git merge topic on main; it stops on \(file)") {
            try await s.disk.stopOnConflict(["merge", "topic"], leaving: "MERGE_HEAD", in: repo)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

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
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            _ = try s.ui.label("1 change · 1 conflict", in: window, inside: editor)
            let rows = try Rows(in: editor, s: s)
            try s.check(rows.offset == 0, "the code at the line's start", got: "\(rows.offset) points sideways")
            let caret = rows.code.selectedRange().location - ("func merge() {\n" as NSString).length
            try ScenarioCheckFailure.requireEqual(caret, 0, "the caret's column in the Result")
        }
        await s.shot("merge-wide-line-start", of: window)

        var numbers = Data()
        try await s.step("Scroll the rows sideways right by \(Int(scrollBy)) points") {
            let rows = try Rows(in: try s.ui.requireDialog("Merge \(file)", in: window), s: s)
            numbers = try rows.numbers(s: s)
            try s.user.scroll(at: rows.middle, by: NSSize(width: scrollBy, height: 0), in: window)
        } expect: {
            let rows = try Rows(in: try s.ui.requireDialog("Merge \(file)", in: window), s: s)
            try s.check(rows.offset == scrollBy, "the code \(Int(scrollBy)) points sideways", got: "\(rows.offset)")
            try s.check(try rows.numbers(s: s) == numbers, "the line numbers where they were", got: "moved")
        }
        await s.shot("merge-wide-right", of: window)

        try await s.step("Scroll the rows up and down") {
            let rows = try Rows(in: try s.ui.requireDialog("Merge \(file)", in: window), s: s)
            try s.user.scroll(at: rows.middle, by: NSSize(width: 0, height: 30), in: window)
        } expect: {
            let rows = try Rows(in: try s.ui.requireDialog("Merge \(file)", in: window), s: s)
            try s.check(
                rows.offset == scrollBy,
                "the code still \(Int(scrollBy)) points sideways",
                got: "\(rows.offset)"
            )
        }
        await s.shot("merge-wide-scrolled", of: window)

        try await s.step("Scroll the rows sideways back by \(Int(scrollBy)) points") {
            let rows = try Rows(in: try s.ui.requireDialog("Merge \(file)", in: window), s: s)
            numbers = try rows.numbers(s: s)
            try s.user.scroll(at: rows.middle, by: NSSize(width: -scrollBy, height: 0), in: window)
        } expect: {
            let rows = try Rows(in: try s.ui.requireDialog("Merge \(file)", in: window), s: s)
            try s.check(rows.offset == 0, "the code at the line's start", got: "\(rows.offset) points sideways")
            try s.check(try rows.numbers(s: s) == numbers, "the line numbers where they were", got: "moved")
        }
        await s.shot("merge-wide-back", of: window)

        try await s.step("Click Cancel") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: editor))
        } expect: {
            try s.check(s.ui.dialog("Merge \(file)", in: window) == nil, "Merge… closed", got: "still open")
        }
    }

    /// The tree row of the file, whatever status follows its name.
    private static func treeRow(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let row = s.ui.treeRows(in: window).first { $0.accessibilityLabel()?.hasPrefix(file) == true }
        return try s.found(row, "a tree row \(file)", got: s.ui.treeRowNames(in: window).joined(separator: " | "))
    }

    /// The rows of Merge…: the scrolled document and the Result's code view in it.
    @MainActor
    private struct Rows {
        let canvas: NSView
        let code: NSTextView

        init(in editor: NSView, s: ScenarioContext) throws {
            let code = UIProbe.subtree(editor).compactMap { $0 as? NSTextView }.first(where: \.isEditable)
            self.code = try s.found(code, "the Result column")
            canvas = try s.found(self.code.enclosingScrollView?.documentView, "the rows of Merge…")
        }

        /// How far the code is scrolled sideways: the Result's code view moves left inside its column.
        var offset: CGFloat {
            let column = code.superview.map { $0.convert(NSPoint.zero, to: canvas).x } ?? 0
            return column - code.convert(NSPoint.zero, to: canvas).x
        }

        /// The middle of the rows on screen, in the window.
        var middle: NSPoint {
            let visible = canvas.visibleRect
            return canvas.convert(NSPoint(x: visible.midX, y: visible.midY), to: nil)
        }

        /// The image of the Result's line numbers of the rows on screen: the last 48 points of the gutter left of
        /// the Result's column, the numbers' column and the markers' beside it.
        func numbers(s: ScenarioContext) throws -> Data {
            let visible = canvas.visibleRect
            let column = code.superview.map { $0.convert(NSPoint.zero, to: canvas).x } ?? 0
            let rect = NSRect(x: column - 48, y: visible.minY, width: 48, height: visible.height)
            let rep = try s.found(canvas.bitmapImageRepForCachingDisplay(in: rect), "an image of the line numbers")
            canvas.cacheDisplay(in: rect, to: rep)
            return try s.found(rep.representation(using: .png, properties: [:]), "a PNG of the line numbers")
        }
    }
}
