import DrakkarCore
import DrakkarServices
import Foundation

/// How a split places its two halves.
package enum SplitAxis: Sendable, Hashable {
    /// Side by side, the second half on the right.
    case sideBySide
    /// Stacked, the second half below.
    case stacked
}

/// The panes of a tab as a tree of two-way splits; leaves are pane ids.
package indirect enum PaneTree: Sendable, Hashable {
    case pane(UUID)
    case split(SplitAxis, ratio: Double, PaneTree, PaneTree)

    /// Pane ids top-left to bottom-right.
    package var leaves: [UUID] {
        switch self {
        case .pane(let id): [id]
        case .split(_, _, let first, let second): first.leaves + second.leaves
        }
    }

    /// The first pane of the tree.
    package var firstLeaf: UUID {
        switch self {
        case .pane(let id): id
        case .split(_, _, let first, _): first.firstLeaf
        }
    }

    /// Share of the space each split gives its first half, depth-first: a split, then the splits
    /// of its first half, then those of its second.
    package var ratios: [Double] {
        switch self {
        case .pane: []
        case .split(_, let ratio, let first, let second): [ratio] + first.ratios + second.ratios
        }
    }

    /// The same tree with the split ratios replaced, in ``ratios`` order; splits past the end keep theirs.
    package func withRatios(_ ratios: [Double]) -> PaneTree {
        var remaining = ratios[...]
        return replacingRatios(&remaining)
    }

    private func replacingRatios(_ remaining: inout ArraySlice<Double>) -> PaneTree {
        switch self {
        case .pane:
            return self
        case .split(let axis, let ratio, let first, let second):
            let newRatio = remaining.popFirst() ?? ratio
            let newFirst = first.replacingRatios(&remaining)
            return .split(axis, ratio: newRatio, newFirst, second.replacingRatios(&remaining))
        }
    }

    /// Splits pane `target` in two, putting `newPane` in the second half; unchanged when `target` is missing.
    package func inserting(_ newPane: UUID, beside target: UUID, axis: SplitAxis) -> PaneTree {
        switch self {
        case .pane(let id):
            id == target ? .split(axis, ratio: 0.5, .pane(id), .pane(newPane)) : self
        case .split(let splitAxis, let ratio, let first, let second):
            .split(
                splitAxis,
                ratio: ratio,
                first.inserting(newPane, beside: target, axis: axis),
                second.inserting(newPane, beside: target, axis: axis)
            )
        }
    }

    /// The tree on the left and `newPane` in the right half, full height.
    package func addingRight(_ newPane: UUID) -> PaneTree {
        .split(.sideBySide, ratio: 0.5, self, .pane(newPane))
    }

    /// The tree without pane `target`, its sibling taking the space; `nil` when nothing is left.
    package func removing(_ target: UUID) -> PaneTree? {
        switch self {
        case .pane(let id):
            return id == target ? nil : self
        case .split(let axis, let ratio, let first, let second):
            switch (first.removing(target), second.removing(target)) {
            case (let first?, let second?): return .split(axis, ratio: ratio, first, second)
            case (let remaining?, nil), (nil, let remaining?): return remaining
            case (nil, nil): return nil
            }
        }
    }

    /// Converts to the persisted layout, looking up what each pane runs.
    func layout(_ state: (UUID) -> PaneState?) -> PaneLayout? {
        switch self {
        case .pane(let id):
            return state(id).map(PaneLayout.pane)
        case .split(let axis, let ratio, let first, let second):
            switch (first.layout(state), second.layout(state)) {
            case (let first?, let second?):
                return .split(
                    SplitLayout(
                        axis: axis == .sideBySide ? .sideBySide : .stacked,
                        ratio: ratio,
                        first: first,
                        second: second
                    )
                )
            case (let remaining?, nil), (nil, let remaining?): return remaining
            case (nil, nil): return nil
            }
        }
    }

    /// Builds a tree from a persisted layout, making a pane for each saved one.
    static func restore(_ layout: PaneLayout, makePane: (PaneState) -> UUID) -> PaneTree {
        switch layout {
        case .pane(let state):
            return .pane(makePane(state))
        case .split(let split):
            return .split(
                split.axis == .sideBySide ? .sideBySide : .stacked,
                ratio: split.ratio,
                restore(split.first, makePane: makePane),
                restore(split.second, makePane: makePane)
            )
        }
    }
}
