extension MergeEditorModel {
    /// What the bar over the columns offers and says.
    package struct Toolbar: Sendable, Hashable {
        /// Left, Right and All: whether the side, or both, still has a non-conflicting change to apply.
        package let appliesLeft: Bool
        package let appliesRight: Bool
        package let appliesBoth: Bool
        package let resolvesSimple: Bool
        /// ↑ and ↓: an unresolved conflict to move to.
        package let movesBetweenConflicts: Bool
        /// The fold button expands the unchanged runs, else collapses them: it shows what a click does.
        package let foldExpands: Bool
        /// Every change resolved: the counter turns from waiting to done.
        package let isDone: Bool
        package let summary: String
    }

    package var toolbar: Toolbar {
        let fromLeft = openNonConflicting(.left)
        let fromRight = openNonConflicting(.right)
        return Toolbar(
            appliesLeft: fromLeft > 0,
            appliesRight: fromRight > 0,
            appliesBoth: fromLeft + fromRight > 0,
            resolvesSimple: simpleConflictCount > 0,
            movesBetweenConflicts: openConflictCount > 0,
            foldExpands: isCollapsed,
            isDone: !hasUnaccepted,
            summary: summary
        )
    }

    /// A button of a side's gutter.
    package enum GutterAction: Sendable, Hashable {
        /// `»` or `«`: accept the side into the result.
        case take
        /// Take the side after the other one already taken in a conflict.
        case append
        /// `×`.
        case ignore
    }
}

extension MergeEditorModel.Change {
    /// The buttons of a side's gutter from left to right: `× »` on the left, `« ×` on the right, the take button
    /// next to the result.
    package func gutterActions(of side: MergeEditorModel.Side) -> [MergeEditorModel.GutterAction] {
        var actions: [MergeEditorModel.GutterAction] = []
        if canTake(side) { actions.append(takeAppends(side) ? .append : .take) }
        if canIgnore(side) { actions.append(.ignore) }
        return side == .left ? actions.reversed() : actions
    }
}
