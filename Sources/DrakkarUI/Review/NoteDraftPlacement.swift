import DrakkarState

extension NoteDraft.Place {
    /// The diff line the editor shows under.
    var lineID: DiffLineID {
        get { onRemovedLine ? .old(line) : .new(line) }
        set {
            switch newValue {
            case .old(let number): (line, onRemovedLine) = (number, true)
            case .new(let number): (line, onRemovedLine) = (number, false)
            }
        }
    }
}

extension DiffDocument {
    /// Returns where a note being written belongs in this document, the file read again.
    ///
    /// A line still there as it was keeps it; a line a write above it moved, found once as it was, takes
    /// it along; otherwise it goes to the nearest line left, so its text is never lost. A note on a range
    /// is not looked for by text: its rows may repeat. It never lands on a line with a saved note, which
    /// Save would give a second note.
    ///
    /// - Parameters:
    ///   - place: Where the note was being written.
    ///   - notedLines: Lines of the file with a saved note, other than the note being edited.
    /// - Returns: The place, or `place` itself when the document has no line to go to.
    func settle(_ place: NoteDraft.Place, notedLines: Set<DiffLineID>) -> NoteDraft.Place {
        let line = place.lineID
        let current = text(of: line)
        let isFree = !notedLines.contains(line)
        var settled = place
        if let rowText = place.rowText {
            if current == rowText, isFree { return place }
            if place.range == nil, let moved = onlyLine(withText: rowText, removed: place.onRemovedLine),
                !notedLines.contains(moved)
            {
                settled.lineID = moved
                return settled
            }
        } else if current != nil, isFree {
            return place
        }
        guard let nearest = nearestLine(to: line, excluding: notedLines) else { return place }
        settled.lineID = nearest
        if place.rowText != nil { settled.rowText = text(of: nearest) }
        return settled
    }
}
