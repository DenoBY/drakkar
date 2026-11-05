import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

// MARK: - The tree of a Settings page

extension ScenarioContext {
    /// The chevron of the tree's row that reads `name`, the first button in that row.
    func treeChevron(ofRow name: String, in window: NSWindow) throws(ScenarioCheckFailure) -> AccessibleElement {
        let elements = ui.accessibleElements(in: window)
        let index = try found(elements.firstIndex { $0.role == .button && $0.reads(name) }, "the row \(name)")
        let chevron = try found(elements[(index + 1)...].first { $0.role == .button }, "a button after \(name)")
        try check(["Expand", "Collapse"].contains(chevron.name), "the chevron of \(name)", got: chevron.description)
        return chevron
    }

    /// Fails unless the tree's row that reads `name` is lit, or isn't.
    func requireRow(_ name: String, isLit: Bool, in window: NSWindow) throws(ScenarioCheckFailure) {
        let row = try ui.accessibleButton(name, in: window)
        try check(row.isSelected == isLit, "the row \(name) \(isLit ? "lit" : "not lit")", got: "\(row.isSelected)")
    }

    /// Fails while the tree shows a row that reads `name`.
    func requireNoRow(_ name: String, in window: NSWindow) throws(ScenarioCheckFailure) {
        try check(ui.accessibleButtons(name, in: window).isEmpty, "no row \(name)", got: ui.buttonSummary(in: window))
    }
}

// MARK: - The Markdown switch of a Settings editor

extension ScenarioContext {
    /// The segments of the switch on screen in `window`, none for an editor without one.
    ///
    /// Accessibility does not list them as elements, so ``UIProbe/accessibleElements(in:)`` would miss them
    /// on any line and prove no absence: they are looked up among the views.
    func markdownSegments(in window: NSWindow) -> [NSView] {
        let names = MarkdownViewMode.allCases.map(\.segmentName)
        return ui.views(in: window).filter {
            $0.accessibilityRole() == .radioButton && names.contains($0.accessibilityLabel() ?? "")
        }
    }

    /// Clicks the segment of `mode` in the window: a segment answers a click, not an accessibility press.
    func clickMarkdownMode(_ mode: MarkdownViewMode, in window: NSWindow) throws(ScenarioCheckFailure) {
        let segment = try found(
            markdownSegments(in: window).first { $0.accessibilityLabel() == mode.segmentName },
            "the segment \(mode.segmentName)"
        )
        try UIProbe.requireWhole(segment, "the segment \(mode.segmentName)")
        let middle = NSPoint(x: segment.bounds.midX, y: segment.bounds.midY)
        try user.click(at: segment.convert(middle, to: nil), in: window)
    }

    /// Fails unless the switch lights `mode` alone and the editor really shows it: the code alone, the code
    /// beside the page, or the page over the whole editor.
    func requireMarkdownMode(_ mode: MarkdownViewMode, in window: NSWindow) throws(ScenarioCheckFailure) {
        let segments = markdownSegments(in: window)
        try ScenarioCheckFailure.requireEqual(segments.count, MarkdownViewMode.allCases.count, "the segments")
        let lit = segments.filter { $0.accessibilityValue() as? Bool == true }.compactMap { $0.accessibilityLabel() }
        try ScenarioCheckFailure.requireEqual(lit, [mode.segmentName], "the segment lit")
        let page = shownMarkdownPage(in: window)
        switch mode {
        case .editor:
            try check(page == nil, "no page over the code", got: "a page")
        case .split:
            let shown = try found(page, "the page beside the code")
            let whole = try found(shown.superview, "the editor").bounds.width
            let code = try ui.editorText(in: window).frame.width
            try check(shown.frame.width < whole, "the page narrower than \(whole)", got: "\(shown.frame.width)")
            try check(code < whole, "the code narrower than \(whole)", got: "\(code)")
        case .preview:
            let shown = try found(page, "the page over the code")
            let whole = try found(shown.superview, "the editor").bounds.width
            try ScenarioCheckFailure.requireEqual(shown.frame.width, whole, "the page's width")
        }
    }

    /// Fails unless no editor in `window` shows the switch.
    func requireNoMarkdownSwitch(in window: NSWindow) throws(ScenarioCheckFailure) {
        let names = markdownSegments(in: window).compactMap { $0.accessibilityLabel() }
        try check(names.isEmpty, "no Markdown switch", got: names.joined(separator: ", "))
    }

    /// Fails unless the loaded page's `selector` holds `text`: the Markdown drawn, which a picture can't prove.
    func requireMarkdownPage(_ selector: String, holds text: String, in window: NSWindow) async throws {
        let page = try found(shownMarkdownPage(in: window), "the page")
        try check(page.isLoaded, "the page loaded", got: "not yet")
        let read = await page.evaluate(
            "return document.querySelector(selector)?.textContent ?? ''",
            ["selector": selector]
        )
        let shown = read as? String ?? ""
        try check(shown.contains(text), "“\(text)” in \(selector)", got: shown)
    }

    private func shownMarkdownPage(in window: NSWindow) -> MarkdownPreviewView? {
        ui.views(in: window).lazy.compactMap { $0 as? MarkdownPreviewView }.first
    }
}

extension MarkdownViewMode {
    /// What VoiceOver would call its segment.
    fileprivate var segmentName: String { rawValue.capitalized }
}
