import Foundation

/// Where the editor's caret stands while the find bar is open.
///
/// The selection never covers a match there: the current match is the view's own pill, the same with
/// either focus, and a selection drawn over it would hide it (in grey when the find field has focus).
/// Closing the bar (Esc or the close button) selects nothing either: the caret stays at the end of the current match.
enum FindCaret {
    /// The index of the match to make current: the first one at or after the caret.
    ///
    /// A caret parked at the end of the current match stands for that match, so a longer query or a
    /// changed option keeps it instead of jumping to the next one.
    static func nearest(in matches: [NSRange], selection: NSRange, current: NSRange?) -> Int? {
        var anchor = selection.location
        if selection.length == 0, let current, NSMaxRange(current) == anchor {
            anchor = current.location
        }
        return matches.firstIndex { $0.location >= anchor } ?? (matches.isEmpty ? nil : 0)
    }

    /// The caret after `match` became current: at its end, nothing selected.
    static func caret(after match: NSRange) -> NSRange {
        NSRange(location: NSMaxRange(match), length: 0)
    }

    /// The selection to set once `current` is shown, `nil` to keep it: one that covers a match (a query
    /// seeded from it, say) becomes the caret at the end of the current match.
    static func selection(_ selection: NSRange, over matches: [NSRange], current: NSRange?) -> NSRange? {
        guard let current, selection.length > 0,
            matches.contains(where: { NSIntersectionRange($0, selection).length > 0 })
        else { return nil }
        return caret(after: current)
    }
}
