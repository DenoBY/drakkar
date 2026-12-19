#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

// MARK: - Files panel and file tabs

extension UIProbe {
    /// The files of `project`: its tree, file tabs and searches.
    func files(of project: ProjectStore) throws(ScenarioCheckFailure) -> FilesStore {
        guard let provider = app.launched.files else {
            throw ScenarioCheckFailure(expected: "the files installed", actual: "none")
        }
        return provider.store(for: project)
    }

    /// The rows of the Files tree on screen, top to bottom, as VoiceOver names them: `src/`, `.env · ignored`.
    func treeRows(in window: NSWindow) -> [NSView] {
        views(in: window).compactMap { $0 as? FilesSidebarView }.flatMap(Self.subtree)
            .filter { $0.isAccessibilityElement() && $0.accessibilityRole() == .button && Self.isTreeRow($0) }
            .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }

    /// The names of the tree's rows on screen, top to bottom.
    func treeRowNames(in window: NSWindow) -> [String] {
        treeRows(in: window).compactMap { $0.accessibilityLabel() }
    }

    /// The tree row named `name`, or a failure listing the rows there are.
    func treeRow(_ name: String, in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        guard let row = treeRows(in: window).first(where: { $0.accessibilityLabel() == name }) else {
            throw ScenarioCheckFailure(
                expected: "a tree row “\(name)”",
                actual: "rows: \(treeRowNames(in: window).joined(separator: " | "))"
            )
        }
        return row
    }

    /// The tree row of `file`, whatever status follows its name.
    func treeRow(startingWith file: String, in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        guard let row = treeRows(in: window).first(where: { $0.accessibilityLabel()?.hasPrefix(file) == true }) else {
            throw ScenarioCheckFailure(
                expected: "a tree row \(file)",
                actual: treeRowNames(in: window).joined(separator: " | ")
            )
        }
        return row
    }

    /// A row is a cell of the tree's table; the sidebar's other buttons (the eye, Project | Changes) are not.
    private static func isTreeRow(_ view: NSView) -> Bool {
        var parent = view.superview
        while let current = parent {
            if current is NSTableView { return true }
            parent = current.superview
        }
        return false
    }

    /// The tree button in the Files header row labelled `label`, such as `Show excluded folders` (the eye).
    func treeButton(_ label: String, in window: NSWindow) throws(ScenarioCheckFailure) -> ChromeButton {
        let found = views(in: window).compactMap { $0 as? FilesSidebarView }.flatMap(Self.subtree)
            .compactMap { $0 as? ChromeButton }.first { $0.accessibilityLabel() == label }
        guard let found else {
            throw ScenarioCheckFailure(
                expected: "the “\(label)” button in the Files header row",
                actual: summary(of: window)
            )
        }
        return found
    }

    /// The Open file panel (⇧⌘O), while it is open.
    func quickOpen(in window: NSWindow) -> QuickOpenPanel? {
        views(in: window).compactMap { $0 as? QuickOpenPanel }.first
    }

    /// The Find in files panel (⇧⌘F), while it is open.
    func findInFiles(in window: NSWindow) -> FindInFilesPanel? {
        views(in: window).compactMap { $0 as? FindInFilesPanel }.first
    }

    /// The editor's text view in `window`, while a file is shown.
    func editorText(in window: NSWindow) throws(ScenarioCheckFailure) -> NSTextView {
        let found = views(in: window).compactMap { $0 as? NSTextView }.first { Self.isCodeView($0) }
        guard let found else {
            throw ScenarioCheckFailure(expected: "the editor on screen", actual: summary(of: window))
        }
        return found
    }

    /// The syntax role the editor draws the first `piece` of its text in, told by colour and style;
    /// `nil` for plain text, or a failure when the text has no such piece.
    ///
    /// Of roles of one colour the one whose own style is the most of the text's wins: a doc tag, not
    /// the doc comment it shares its colour with.
    func syntaxRole(of piece: String, in editor: NSTextView) throws(ScenarioCheckFailure) -> SyntaxRole? {
        try syntaxLook(of: piece, in: editor).role
    }

    /// The syntax role and the style the editor draws the first `piece` after `context` in, as
    /// ``syntaxRole(of:in:)`` tells them: `serviceClass` after `self::` is a function in italic.
    func syntaxLook(of piece: String, after context: String = "", in editor: NSTextView)
        throws(ScenarioCheckFailure) -> (role: SyntaxRole?, style: SyntaxStyle)
    {
        let range = (editor.string as NSString).range(of: context + piece)
        guard range.location != NSNotFound, let storage = editor.textStorage else {
            throw ScenarioCheckFailure(expected: "“\(context + piece)” in the editor", actual: editor.string)
        }
        let attributes = storage.attributes(at: range.location + (context as NSString).length, effectiveRange: nil)
        let color = attributes[.foregroundColor] as? NSColor
        var style: SyntaxStyle = []
        if let font = attributes[.font] as? NSFont {
            let traits = NSFontManager.shared.traits(of: font)
            if traits.contains(.italicFontMask) { style.insert(.italic) }
            if traits.contains(.boldFontMask) { style.insert(.bold) }
        }
        if (attributes[.underlineStyle] as? Int ?? 0) != 0 { style.insert(.underline) }
        let plain = Theme.Color.textTerminal.nsColor
        let role = SyntaxRole.allCases
            .filter { role in
                (role.color?.nsColor ?? plain) == color && role.style.isSubset(of: style)
                    && (role.color != nil || !style.isEmpty)
            }
            .max { $0.style.rawValue.nonzeroBitCount < $1.style.rawValue.nonzeroBitCount }
        return (role, style)
    }

    /// Whether `color` is drawn within a point of `point` in `view`, over what is under it: a guide a
    /// point wide, the editor's right margin.
    func draws(_ color: NSColor, near point: NSPoint, in view: NSView) throws(ScenarioCheckFailure) -> Bool {
        let rect = NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2).integral
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) else {
            throw ScenarioCheckFailure(expected: "a bitmap of \(type(of: view))", actual: "none")
        }
        view.cacheDisplay(in: rect, to: bitmap)
        // The bitmap holds the display's colours: the colour is compared as drawn there.
        guard let target = color.usingColorSpace(bitmap.colorSpace) else {
            throw ScenarioCheckFailure(expected: "\(color) in the bitmap's colours", actual: "none")
        }
        let tolerance = 0.015
        return (0..<bitmap.pixelsHigh).contains { y in
            (0..<bitmap.pixelsWide).contains { x in
                guard let drawn = bitmap.colorAt(x: x, y: y) else { return false }
                return abs(drawn.redComponent - target.redComponent) < tolerance
                    && abs(drawn.greenComponent - target.greenComponent) < tolerance
                    && abs(drawn.blueComponent - target.blueComponent) < tolerance
            }
        }
    }

    /// True for the editor's code view, as opposed to a field's editor.
    static func isCodeView(_ view: NSView) -> Bool {
        String(describing: type(of: view)) == "CodeTextView"
    }
}

// MARK: - Merge…

extension UIProbe {
    /// The control VoiceOver calls `label` in Merge…, such as Resolve simple in its toolbar.
    func mergeControl(_ label: String, in editor: NSView) throws(ScenarioCheckFailure) -> NSControl {
        let controls = Self.subtree(editor).compactMap { $0 as? NSControl }
        guard let found = controls.first(where: { Self.isOnScreen($0) && $0.accessibilityLabel() == label }) else {
            throw ScenarioCheckFailure(
                expected: "“\(label)” in Merge…",
                actual: controls.compactMap { $0.accessibilityLabel() }.joined(separator: " | ")
            )
        }
        return found
    }

    /// The text of Merge…'s Result: its one editable column.
    func mergeResult(in editor: NSView) throws(ScenarioCheckFailure) -> String {
        guard let text = Self.subtree(editor).compactMap({ $0 as? NSTextView }).first(where: \.isEditable) else {
            throw ScenarioCheckFailure(expected: "the Result column", actual: "none")
        }
        return text.string
    }

    /// The `×` of the right side of a conflict whose left side is taken, once the right gutter shows that side
    /// still waiting: `«` to append it and `×` to ignore it.
    ///
    /// - Parameter editor: The Merge… dialog.
    /// - Returns: The right gutter's `×`.
    /// - Throws: A failure naming the gutter buttons on screen when the right side's are not both there.
    func mergeRightSideWaiting(in editor: NSView) throws(ScenarioCheckFailure) -> NSView {
        let middle = editor.convert(NSPoint(x: editor.bounds.midX, y: 0), to: nil).x
        // The gutters are made anew on each change and laid out on the next pass.
        let right = Self.subtree(editor).filter { view in
            view is NSControl && Self.isOnScreen(view) && view.convert(view.bounds, to: nil).midX > middle
        }
        let labels = right.compactMap { $0.accessibilityLabel() }
        let ignore = right.first { $0.accessibilityLabel() == "Ignore" }
        guard labels.contains("Append to Result"), let ignore else {
            throw ScenarioCheckFailure(
                expected: "« Append to Result and × Ignore in the right gutter",
                actual: labels.joined(separator: " | ")
            )
        }
        return ignore
    }
}

// MARK: - Steps in Files

extension ScenarioContext {
    /// Makes shop with `file` holding `text`, opens it, then ⇧⌘E and `file` in the tree; `opened` says what the
    /// editor has to show besides `text`.
    func openNewFile(
        _ file: String,
        holding text: String,
        task: String,
        opened: (NSTextView) throws -> Void
    ) async throws -> NSWindow {
        let repo = try await prepare(task) {
            let repo = try await disk.makeGitRepository("shop")
            try await disk.commit("Add \(file)", writing: [file: text], in: repo)
            return repo
        }
        let window = try await openProject(repo)

        try await step("Press ⇧⌘E (Files)") {
            try user.press("e", [.command, .shift], in: window)
        } expect: {
            _ = try ui.treeRow(file, in: window)
        }

        try await step("Click \(file) in the tree") {
            try user.press(try ui.treeRow(file, in: window))
        } expect: {
            let editor = try ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, text, "the editor's text")
            try opened(editor)
        }
        return window
    }

    /// ⇧⌘E, `file` in the tree, Merge… over it; `opened` says what the open Merge… has to show.
    func openMerge(
        of file: String,
        project: ProjectStore,
        in window: NSWindow,
        opened: (DialogView) throws -> Void
    ) async throws {
        try await step("Press ⇧⌘E (Files)") {
            try user.press("e", [.command, .shift], in: window)
        } expect: {
            try check(
                project.viewState.mode == .workspaces && project.viewState.isFilesPanelShown,
                "the Files panel",
                got: "\(project.viewState.mode)"
            )
            _ = try ui.treeRow(startingWith: file, in: window)
        }

        try await step("Click \(file) in the tree") {
            try user.press(try ui.treeRow(startingWith: file, in: window))
        } expect: {
            _ = try ui.button("Merge…", in: window)
        }

        try await step("Click Merge… over the file", within: .seconds(30)) {
            try user.press(try ui.button("Merge…", in: window))
        } expect: {
            try opened(try ui.requireDialog("Merge \(file)", in: window))
        }
    }

    /// Presses Return outside the editor: the keyboard goes into it.
    func pressReturnIntoEditor(in window: NSWindow) async throws {
        try await step("Press Return to go into the editor") {
            user.type("\n", in: window)
        } expect: {
            let editor = try ui.editorText(in: window)
            try check(window.firstResponder === editor, "the editor focused", got: "\(ui.focus(in: window)) focused")
        }
    }
}
#endif
