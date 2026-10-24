import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

// MARK: - Files mode

extension UIProbe {
    /// The Files mode of `project`: its tree, editor tabs and searches.
    func files(of project: ProjectStore) throws(ScenarioCheckFailure) -> FilesStore {
        guard let provider = app.launched.files else {
            throw ScenarioCheckFailure(expected: "the Files mode installed", actual: "none")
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

    /// A row is a cell of the tree's table; the sidebar's other buttons (the eye, Project | Changes) are not.
    private static func isTreeRow(_ view: NSView) -> Bool {
        var parent = view.superview
        while let current = parent {
            if current is NSTableView { return true }
            parent = current.superview
        }
        return false
    }

    /// The tree header button labelled `label`, such as `Show ignored files` (the eye).
    func treeButton(_ label: String, in window: NSWindow) throws(ScenarioCheckFailure) -> ChromeButton {
        let found = views(in: window).compactMap { $0 as? FilesSidebarView }.flatMap(Self.subtree)
            .compactMap { $0 as? ChromeButton }.first { $0.accessibilityLabel() == label }
        guard let found else {
            throw ScenarioCheckFailure(expected: "the “\(label)” button over the tree", actual: summary(of: window))
        }
        return found
    }

    /// The Open file panel (⌘P), while it is open.
    func quickOpen(in window: NSWindow) -> QuickOpenPanel? {
        views(in: window).compactMap { $0 as? QuickOpenPanel }.first
    }

    /// The Find in files panel (⇧⌘F), while it is open.
    func findInFiles(in window: NSWindow) -> FindInFilesPanel? {
        views(in: window).compactMap { $0 as? FindInFilesPanel }.first
    }

    /// The match rows of Find in files, as VoiceOver reads them: `src/checkout.py:3 · SHIPPING_FEE = 5`.
    func findHits(in panel: FindInFilesPanel) -> [AccessibleElement] {
        let list = Self.subtree(panel).first { $0.accessibilityRole() == .list && $0.accessibilityLabel() == "Matches" }
        let rows = (list?.accessibilityChildren() ?? []).map { AccessibleElement(object: $0 as AnyObject, depth: 0) }
        return rows.filter { $0.role == .button }
    }

    /// The editor's text view in `window`, while a file is shown.
    func editorText(in window: NSWindow) throws(ScenarioCheckFailure) -> NSTextView {
        let found = views(in: window).compactMap { $0 as? NSTextView }.first { Self.isCodeView($0) }
        guard let found else {
            throw ScenarioCheckFailure(expected: "the editor on screen", actual: summary(of: window))
        }
        return found
    }

    /// The syntax role the editor colours the first `piece` of its text with; `nil` for plain text, or
    /// a failure when the text has no such piece.
    func syntaxRole(of piece: String, in editor: NSTextView) throws(ScenarioCheckFailure) -> SyntaxRole? {
        let range = (editor.string as NSString).range(of: piece)
        guard range.location != NSNotFound, let storage = editor.textStorage else {
            throw ScenarioCheckFailure(expected: "“\(piece)” in the editor", actual: editor.string)
        }
        let color = storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor
        return SyntaxRole.allCases.first { $0.color.nsColor == color }
    }

    /// True for the editor's code view, as opposed to a field's editor.
    static func isCodeView(_ view: NSView) -> Bool {
        String(describing: type(of: view)) == "CodeTextView"
    }
}
