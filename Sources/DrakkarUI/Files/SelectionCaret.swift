import Foundation

/// Which end of the editor's selection the caret stands at: the end that moves.
///
/// AppKit keeps its selection anchor to itself, so the caret follows what it does. A selection made
/// in one step (a double-click, ⌘A, closing the find bar, undo) is anchored at its start, the caret at
/// its end; one extended with ⇧ and the arrows or with the mouse keeps its anchor, and the caret goes
/// to the end that moved.
enum SelectionCaret {
    /// Where Esc leaves the caret: at the selection's active end, `nil` when nothing is selected.
    static func collapsed(_ selection: NSRange, caret: Int) -> Int? {
        guard selection.length > 0 else { return nil }
        return min(max(caret, selection.location), NSMaxRange(selection))
    }

    /// The caret's offset for `selection`: its active end, clamped into it; the insertion point when empty.
    static func offset(in selection: NSRange, caret: Int) -> Int {
        collapsed(selection, caret: caret) ?? selection.location
    }

    /// The caret in `new`, which ⇧ and an arrow or a drag made of `old` with its caret at `caret`.
    static func extended(_ new: NSRange, from old: NSRange, caret: Int) -> Int {
        let start = new.location
        let end = NSMaxRange(new)
        guard new.length > 0 else { return start }
        if new == old { return caret == start ? start : end }
        let anchor = caret == old.location ? NSMaxRange(old) : old.location
        if start == anchor { return end }
        if end == anchor { return start }
        // The anchor was not where it was thought to be: the end that stayed put is the anchor.
        return end == NSMaxRange(old) ? start : end
    }
}
