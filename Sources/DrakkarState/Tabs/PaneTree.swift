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

/// A side of a pane where another pane can be put.
package enum PaneEdge: Sendable, Hashable, CaseIterable {
    case left, right, top, bottom

    /// The axis of the split a pane put on this side makes.
    package var axis: SplitAxis {
        self == .left || self == .right ? .sideBySide : .stacked
    }

    /// True when the pane put here takes the split's first half: the left or the top.
    var isFirst: Bool {
        self == .left || self == .top
    }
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

    /// True when `other` places the same panes the same way, whatever the split sizes.
    package func hasSameShape(as other: PaneTree) -> Bool {
        switch (self, other) {
        case (.pane(let id), .pane(let otherID)):
            id == otherID
        case (.split(let axis, _, let first, let second), .split(let otherAxis, _, let otherFirst, let otherSecond)):
            axis == otherAxis && first.hasSameShape(as: otherFirst) && second.hasSameShape(as: otherSecond)
        default:
            false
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

    /// Splits pane `target` 50/50, putting `newPane` in the half on `edge`; unchanged when `target` is missing.
    package func inserting(_ newPane: UUID, at edge: PaneEdge, of target: UUID) -> PaneTree {
        switch self {
        case .pane(let id):
            guard id == target else { return self }
            return edge.isFirst
                ? .split(edge.axis, ratio: 0.5, .pane(newPane), .pane(id))
                : .split(edge.axis, ratio: 0.5, .pane(id), .pane(newPane))
        case .split(let axis, let ratio, let first, let second):
            return .split(
                axis,
                ratio: ratio,
                first.inserting(newPane, at: edge, of: target),
                second.inserting(newPane, at: edge, of: target)
            )
        }
    }

    /// The same tree with panes `one` and `other` in each other's places; the splits and their
    /// ratios stay, so each pane takes the size of the place it goes to.
    package func swapping(_ one: UUID, _ other: UUID) -> PaneTree {
        switch self {
        case .pane(let id) where id == one: .pane(other)
        case .pane(let id) where id == other: .pane(one)
        case .pane: self
        case .split(let axis, let ratio, let first, let second):
            .split(axis, ratio: ratio, first.swapping(one, other), second.swapping(one, other))
        }
    }

    /// The same tree with pane `old` replaced by `new` in its place.
    package func replacing(_ old: UUID, with new: UUID) -> PaneTree {
        switch self {
        case .pane(let id): id == old ? .pane(new) : self
        case .split(let axis, let ratio, let first, let second):
            .split(axis, ratio: ratio, first.replacing(old, with: new), second.replacing(old, with: new))
        }
    }

    /// The tree on top and `newPane` in the bottom half, full width.
    package func addingBelow(_ newPane: UUID) -> PaneTree {
        .split(.stacked, ratio: 0.5, self, .pane(newPane))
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

    /// The pane that takes the focus when pane `target` goes: the one of its sibling nearest to it.
    ///
    /// - Returns: `nil` when `target` is not in the tree or is its only pane.
    func neighbor(of target: UUID) -> UUID? {
        guard case .split(_, _, let first, let second) = self else { return nil }
        if first == .pane(target) { return second.firstLeaf }
        if second == .pane(target) { return first.leaves.last }
        return first.neighbor(of: target) ?? second.neighbor(of: target)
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
