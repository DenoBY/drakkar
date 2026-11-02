import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// The Files editor with one line far down a file too long for the window: the editor scrolls
/// sideways from the moment the file opens, before that line is on screen, and scrolled down to the
/// line and sideways it shows the line's end.
enum FilesWideLineScenario {
    static let file = "wide.txt"
    static let marker = "FARRIGHTMARKER"
    /// Lines in the file: too many to lay out on opening; a file of 150 short lines is laid out whole.
    static let lineCount = 1_000
    /// Which line is too long: far below the first screen, which is all the editor lays out on opening.
    static let wideLineNumber = 600
    static let wideLine = "total(" + String(repeating: "argument, ", count: 60) + marker + ")"
    static let text =
        (1...lineCount).map { $0 == wideLineNumber ? wideLine : "line \($0)" }.joined(separator: "\n") + "\n"
    /// How far the wheel scrolls sideways: well past what a 1440-point window shows of the line.
    static let scrollBy: CGFloat = 20_000

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/EditorPane.swift",
            "Sources/DrakkarUI/Files/CodeGutter.swift",
            "Sources/DrakkarUI/Files/CodeTextView.swift",
        ),
        summary: "A too-long line far down a file: the editor scrolls sideways on opening and shows the line's end"
    ) { s in
        let task = "Make shop with \(file): \(lineCount) short lines, line \(wideLineNumber) too long"
        let repo = try await s.prepare(task) {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add \(file)", writing: [file: text], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)

        try await s.step("Press ⌘5 (Files)") {
            try s.user.press("5", .command, in: window)
        } expect: {
            _ = try s.ui.treeRow(file, in: window)
        }

        try await s.step("Click \(file) in the tree") {
            try s.user.press(try s.ui.treeRow(file, in: window))
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, text, "the editor's text")
            let clip = try Self.scrollView(of: editor).contentView
            try s.check(
                editor.frame.width > clip.bounds.width,
                "the text wider than the editor, \(clip.bounds.width) points",
                got: "\(editor.frame.width) points"
            )
        }
        await s.shot("opened", of: window)

        try await s.step("Scroll the editor down to line \(wideLineNumber)") {
            let editor = try s.ui.editorText(in: window)
            let scroll = try Self.scrollView(of: editor)
            let line = try Self.wideLineFrame(in: editor)
            let middle = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            let down = line.midY - scroll.contentView.bounds.midY
            try s.user.scroll(at: middle, by: NSSize(width: 0, height: down), in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            let clip = try Self.scrollView(of: editor).contentView
            let line = try Self.wideLineFrame(in: editor)
            try s.check(
                clip.bounds.minY <= line.minY && line.maxY <= clip.bounds.maxY,
                "line \(wideLineNumber) on screen, \(line.minY)…\(line.maxY)",
                got: "\(clip.bounds.minY)…\(clip.bounds.maxY)"
            )
        }

        try await s.step("Scroll the editor sideways to the end of line \(wideLineNumber)") {
            let scroll = try Self.scrollView(of: try s.ui.editorText(in: window))
            let middle = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            try s.user.scroll(at: middle, by: NSSize(width: scrollBy, height: 0), in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            let clip = try Self.scrollView(of: editor).contentView
            let end = try Self.frame(of: marker + ")", in: editor).maxX
            try s.check(
                // Clear of the scroller's strip at the edge.
                clip.bounds.minX > 0 && clip.bounds.maxX - CGFloat(DesignTokens.Space.s12) >= end,
                "the editor scrolled to \(marker) at \(end) points",
                got: "shows \(clip.bounds.minX)…\(clip.bounds.maxX)"
            )
        }
        await s.shot("line-end", of: window)
    }

    static func scrollView(of editor: NSTextView) throws(ScenarioCheckFailure) -> NSScrollView {
        guard let scroll = editor.enclosingScrollView else {
            throw ScenarioCheckFailure(expected: "the editor's scroll view", actual: "none")
        }
        return scroll
    }

    /// Where the long line is, counted from the first line's frame: laying the long line out would widen
    /// the editor the way scrolling to it does, before the user gets there.
    static func wideLineFrame(in editor: NSTextView) throws(ScenarioCheckFailure) -> NSRect {
        guard let layout = editor.textLayoutManager,
            let fragment = layout.textLayoutFragment(for: layout.documentRange.location)
        else { throw ScenarioCheckFailure(expected: "the first line laid out", actual: "none") }
        let origin = editor.textContainerOrigin
        let first = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
        return first.offsetBy(dx: 0, dy: CGFloat(wideLineNumber - 1) * first.height)
    }

    /// Where the first `piece` of the editor's text is drawn, in the editor's coordinates; laid out if it
    /// is not yet.
    static func frame(of piece: String, in editor: NSTextView) throws(ScenarioCheckFailure) -> NSRect {
        let range = (editor.string as NSString).range(of: piece)
        guard range.location != NSNotFound, let layout = editor.textLayoutManager,
            let content = layout.textContentManager,
            let start = content.location(content.documentRange.location, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length),
            let textRange = NSTextRange(location: start, end: end)
        else { throw ScenarioCheckFailure(expected: "“\(piece)” in the editor", actual: "none") }
        layout.ensureLayout(for: textRange)
        var frame = NSRect.null
        layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, segment, _, _ in
            frame = frame.union(segment)
            return true
        }
        guard !frame.isNull else { throw ScenarioCheckFailure(expected: "“\(piece)” laid out", actual: "no frame") }
        let origin = editor.textContainerOrigin
        return frame.offsetBy(dx: origin.x, dy: origin.y)
    }
}
