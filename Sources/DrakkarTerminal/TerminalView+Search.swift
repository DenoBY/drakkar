import AppKit
import GhosttyKit

// Find in the terminal and scrolling to a row, both through libghostty's binding actions: it searches the
// scrollback on its own thread and paints the matches itself.
extension TerminalView {
    /// Find in this terminal; `nil` while it is closed.
    package var search: TerminalSearch? {
        searchDriver.state
    }

    /// Runs after ``search`` changed; capture the owner weakly.
    package var onSearchChange: (() -> Void)? {
        get { searchDriver.onChange }
        set { searchDriver.onChange = newValue }
    }

    /// Opens find with nothing typed; false when the terminal has not started.
    @discardableResult
    package func beginSearch() -> Bool {
        guard surface != nil else { return false }
        searchDriver.begin()
        return true
    }

    /// Looks for `needle`, case-insensitively, making the match nearest the bottom of the screen current;
    /// empty clears the matches.
    package func setSearchNeedle(_ needle: String) {
        searchDriver.setNeedle(needle)
    }

    /// Moves to the match before or after the current one, scrolling to it.
    ///
    /// - Returns: False when there is no match to move to.
    @discardableResult
    package func moveSearch(_ direction: TerminalSearchDirection) -> Bool {
        searchDriver.move(direction)
    }

    /// Closes find: the matches are no longer painted.
    package func endSearch() {
        cancelJumpCorrection()
        searchDriver.end()
    }

    /// The selected text when it is on one line, for ⌘F to look for; `nil` without one.
    package var singleLineSelection: String? {
        guard let surface else { return nil }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let bytes = text.text, text.text_len > 0 else { return nil }
        let buffer = UnsafeRawBufferPointer(start: bytes, count: Int(text.text_len))
        guard let selection = String(bytes: buffer, encoding: .utf8) else { return nil }
        let trimmed = selection.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed.contains(where: \.isNewline) ? nil : trimmed
    }

    /// The height of a row of text in points; zero before the surface reports it.
    package var rowHeight: CGFloat {
        cellSize.height
    }

    /// Scrolls so that `row` (0 being the oldest in the scrollback) is the first on screen.
    package func scroll(toRow row: Int) {
        markUserScroll()
        performSearchBinding("scroll_to_row:\(max(0, row))")
    }

    /// Runs a binding that may do nothing, such as `end_search` without a search, without a warning.
    ///
    /// - Returns: Whether libghostty did anything; false without a surface.
    @discardableResult
    func performSearchBinding(_ action: String) -> Bool {
        guard let surface else { return false }
        if action.hasPrefix("navigate_search") {
            markUserScroll()
            searchJump.moved(at: .now)
        }
        return action.withCString { ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) }
    }
}
