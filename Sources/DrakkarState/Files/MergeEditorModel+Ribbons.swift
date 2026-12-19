extension MergeEditorModel {
    /// How a side of a change runs through its gutter, between the side's rows and the result's.
    package enum Ribbon: Sendable, Hashable {
        /// The side waits: its rows, the result's and the bend between them filled.
        case open
        /// The side of a conflict still waiting after the other was taken: a faint fill, no strip where a column
        /// has no line.
        case pending
        /// Resolved: a dotted outline.
        case outline
    }
}

extension MergeEditorModel.Change {
    /// How the side runs through its gutter; `nil` where it kept the base, or was taken while the other waits.
    package func ribbon(of side: MergeEditorModel.Side) -> MergeEditorModel.Ribbon? {
        guard kind.changes(side) else { return nil }
        if let waiting = waitingSide { return waiting == side ? .pending : nil }
        return !isResolved && state(of: side) == .open ? .open : .outline
    }

    /// Whether the result's rows are filled in the gutter of `side`: its ribbon waits; in the left gutter, where the
    /// result's numbers are, also while a half-taken conflict waits on either side.
    package func fillsResult(inGutterOf side: MergeEditorModel.Side) -> Bool {
        switch ribbon(of: side) {
        case .open, .pending: true
        case .outline, nil: side == .left && waitingSide != nil
        }
    }

    /// How the result's rows are filled: faint while a half-taken conflict waits, by the change's type while it
    /// waits whole, `nil` once resolved.
    package var resultRibbon: MergeEditorModel.Ribbon? {
        if waitingSide != nil { return .pending }
        return isResolved ? nil : .open
    }

    /// Whether the result's changed words are marked: the change waits and no side is taken.
    package var marksResultWords: Bool { !isResolved && waitingSide == nil }
}
