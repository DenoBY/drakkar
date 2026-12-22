import AppKit
import DrakkarModel
import DrakkarState

/// Find in the file Review shows (⌘F): the editor's find bar over the diff, searching the rows the view shows.
///
/// The bar stays open with its query over another file, another view and a fold opened, and searches them again.
/// The current match takes the diff's line cursor along, as the editor's caret follows it. Review only reads files,
/// so the bar has no Replace.
final class ReviewFind {
    /// A place in the rows: the row and the UTF-16 column in its line.
    typealias Place = (row: Int, column: Int)

    let bar = FindBar(offersReplace: false)
    /// Called when the bar opened or closed, to lay it out.
    var onShowChange: (() -> Void)?
    private let diff: DiffView
    private var matches: [DiffTextMatch] = []
    private var current: Int?
    /// The query and the rows ``matches`` were found for.
    private var searched: Search?
    private var task: Task<Void, Never>?

    /// What a search ran on: the query, the rows and the file they are of.
    private struct Search: Equatable {
        var query: TextQuery
        var text: DiffFindText
        var file: String?
    }

    init(diff: DiffView) {
        self.diff = diff
        bar.onChange = { [weak self] in self?.search() }
        bar.onMove = { [weak self] backwards in self?.step(backwards: backwards) }
        bar.onClose = { [weak self] in self?.close() }
    }

    var isOpen: Bool { bar.isOpen }

    /// ⌘F: opens the bar, or takes the keyboard back to it, its text selected; text picked in one row of the diff
    /// becomes the query.
    func open() {
        if diff.hasKeyboard, let picked = diff.pickedText?.text, !picked.isEmpty,
            picked.utf16.count < Self.longestSeed
        {
            bar.setText(picked)
        }
        let opens = !bar.isOpen
        bar.isOpen = true
        if opens { onShowChange?() }
        bar.superview?.layoutSubtreeIfNeeded()
        bar.focus()
        search()
    }

    /// Esc or ×: closes the bar, the highlights go and the diff gets the keyboard back.
    func close() {
        guard bar.isOpen else { return }
        bar.isOpen = false
        task?.cancel()
        matches = []
        current = nil
        searched = nil
        diff.showFindMatches([], current: nil)
        onShowChange?()
        diff.takeKeyboard()
    }

    /// ↵ and ⌘G go to the next match, ⇧↵ and ⇧⌘G to the previous one, round past either end.
    func step(backwards: Bool) {
        guard bar.isOpen else { return }
        // The matches on screen are for another query or other rows while a newer search runs: search now.
        guard searched == Search(query: bar.query, text: diff.findText, file: shownFile) else {
            search()
            return
        }
        guard let next = FindBar.step(from: current, count: matches.count, backwards: backwards) else { return }
        current = next
        show(reveals: true)
    }

    /// The rows on screen changed: another file starts from its first match, the same file keeps the current one.
    func rowsChanged() {
        guard bar.isOpen else { return }
        search()
    }

    /// The longest picked text ⌘F takes as the query, in UTF-16 units, as in the editor.
    private static let longestSeed = 200

    private var shownFile: String? {
        diff.document.map { [diff.revision, $0.diff.change.path].compactMap(\.self).joined(separator: "\u{0}") }
    }

    /// Searches the rows on screen off the main actor, as the editor searches its text.
    private func search() {
        task?.cancel()
        let query = bar.query
        let file = shownFile
        let isOtherFile = searched.map { $0.file != file } ?? false
        let place = isOtherFile ? nil : self.place()
        let previous = current.flatMap { matches.indices.contains($0) ? matches[$0] : nil }
        task = Task { [weak self] in
            guard let text = self?.diff.findText else { return }
            let outcome = await query.search(in: text.text)
            // Re-check after await: the query, the file or its rows may have changed meanwhile.
            guard !Task.isCancelled, let self, bar.isOpen, bar.query == query, diff.findText == text else { return }
            bar.problem = query.problem(of: outcome)
            var found: [NSRange] = []
            if case .found(let ranges) = outcome { found = ranges }
            matches = text.matches(found)
            searched = Search(query: query, text: text, file: file)
            current = Self.current(in: matches, row: diff.table.index(of:), from: place)
            let moved = current.map { matches[$0] } != previous
            show(reveals: isOtherFile || moved)
        }
    }

    /// Where the next search looks from: the current match, else text picked in a row, else the line cursor.
    private func place() -> Place? {
        if let current, matches.indices.contains(current), let row = diff.table.index(of: matches[current].line) {
            return (row, matches[current].range.lowerBound)
        }
        if let pick = diff.picks.text, let row = diff.table.index(of: pick.line) {
            return (row, pick.range.lowerBound)
        }
        return diff.cursorIndex().map { ($0, 0) }
    }

    /// Shows the matches; a moved current match is scrolled into sight and takes the line cursor.
    private func show(reveals: Bool) {
        diff.showFindMatches(matches, current: current, reveals: reveals)
        bar.showCount(current: current, total: matches.count)
        if reveals, let current { diff.placeCursor(on: matches[current].line) }
    }

    /// The match to make current: the first one at or after `place`, round to the first.
    ///
    /// - Parameters:
    ///   - matches: The matches, top to bottom.
    ///   - row: Tells the row of a line on screen.
    ///   - place: Where to look from; `nil` for the first match.
    /// - Returns: The index of the match; `nil` without matches.
    static func current(in matches: [DiffTextMatch], row: (DiffLineID) -> Int?, from place: Place?) -> Int? {
        guard !matches.isEmpty else { return nil }
        guard let place else { return 0 }
        let after = matches.firstIndex { match in
            guard let row = row(match.line) else { return false }
            return (row, match.range.lowerBound) >= place
        }
        return after ?? 0
    }
}
