import AppKit
import DrakkarCore

/// Where a new pane goes relative to the pane being split.
package enum SplitDirection: Sendable {
    /// Side by side, the new pane on the right.
    case right
    /// Stacked, the new pane below.
    case down
}

/// Tiles panes in a tree of two-way splits with draggable dividers.
///
/// Panes are any views (a terminal, or a terminal with a header); the first view in
/// a pane that accepts first responder receives focus.
package final class SplitView: NSView {
    /// Called with ``ratios`` after the user drags a divider; capture the owner weakly.
    package var onRatiosChange: (([Double]) -> Void)?

    /// Creates a split view showing a single pane.
    package init(pane: NSView) {
        super.init(frame: .zero)
        place(pane, in: self, frame: bounds)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The panes from top-left to bottom-right.
    package var panes: [NSView] {
        subviews.first.map(Self.leaves(of:)) ?? []
    }

    /// Share of the space each split gives its first half, from 0 to 1.
    ///
    /// Depth-first: a split, then the splits of its first half, then those of its second.
    package var ratios: [Double] {
        splits.map(\.ratio)
    }

    /// Moves the dividers to `ratios`, in ``ratios`` order; splits past the end stay where they are.
    package func setRatios(_ ratios: [Double]) {
        // Outer splits first: moving one resizes the splits inside it.
        for (split, ratio) in zip(splits, ratios) { split.ratio = ratio }
    }

    private var splits: [PaneSplit] {
        subviews.first.map(Self.splits(in:)) ?? []
    }

    /// The pane holding the window's first responder, if any.
    package var focusedPane: NSView? {
        guard let responder = window?.firstResponder as? NSView else { return nil }
        return panes.first { responder.isDescendant(of: $0) }
    }

    /// Splits `pane` in two and puts `newPane` in the new half.
    ///
    /// - Parameters:
    ///   - pane: A pane of this split view.
    ///   - direction: Where the new pane goes.
    ///   - newPane: The view to add.
    ///   - focusing: Whether `newPane` takes focus; false keeps it where it was, for an owner that
    ///     decides which pane has it.
    package func split(_ pane: NSView, direction: SplitDirection, adding newPane: NSView, focusing: Bool = true) {
        guard let parent = pane.superview, panes.contains(where: { $0 === pane }) else { return }
        // Moving views between superviews drops first responder, so it is restored below.
        let focused = focusedPane
        let split = PaneSplit(direction: direction)
        split.onDividerDragged = { [weak self] in
            guard let self else { return }
            self.onRatiosChange?(self.ratios)
        }
        place(split, in: parent, frame: pane.frame, replacing: pane)
        split.addArrangedSubview(pane)
        split.addArrangedSubview(newPane)
        split.adjustSubviews()
        let length = direction == .right ? split.bounds.width : split.bounds.height
        split.setPosition((length - split.dividerThickness) / 2, ofDividerAt: 0)
        if focusing {
            focus(newPane)
        } else if let focused {
            focus(focused)
        }
    }

    /// Removes `pane` and gives its space to the sibling.
    ///
    /// Focus moves to the sibling when the removed pane had it.
    package func remove(_ pane: NSView) {
        guard panes.contains(where: { $0 === pane }) else { return }
        // Moving views between superviews drops first responder, so it is restored below.
        let focused = focusedPane
        guard let split = pane.superview as? PaneSplit, let container = split.superview else {
            pane.removeFromSuperview()
            return
        }
        let sibling = split.arrangedSubviews.first { $0 !== pane }
        pane.removeFromSuperview()
        if let sibling {
            sibling.removeFromSuperview()
            place(sibling, in: container, frame: split.frame, replacing: split)
        } else {
            split.removeFromSuperview()
        }
        if focused === pane {
            if let next = sibling.flatMap({ Self.leaves(of: $0).first }) { focus(next) }
        } else if let focused {
            focus(focused)
        }
    }

    /// Moves focus to the next pane, wrapping around.
    package func focusNext() {
        moveFocus(by: 1)
    }

    /// Moves focus to the previous pane, wrapping around.
    package func focusPrevious() {
        moveFocus(by: -1)
    }

    /// Gives keyboard focus to `pane`, unless this view is hidden.
    package func focus(_ pane: NSView) {
        guard !isHiddenOrHasHiddenAncestor, let target = Self.firstResponderCandidate(in: pane) else { return }
        window?.makeFirstResponder(target)
    }

    /// Moves focus to the pane adjacent on `side`; nothing happens at the edge.
    package func focusNeighbour(on side: PaneSide) {
        if let target = focusedPane.flatMap({ neighbour(of: $0, on: side) }) { focus(target) }
    }

    /// The pane adjacent to `pane` on `side`, as ``focusNeighbour(on:)`` finds it; `nil` at the edge.
    package func neighbour(of pane: NSView, on side: PaneSide) -> NSView? {
        let panes = self.panes
        guard let current = panes.firstIndex(where: { $0 === pane }) else { return nil }
        // Frames in this view's space, y growing downward whatever the flipping of the views.
        let frames = panes.map { pane -> CGRect in
            let frame = convert(pane.bounds, from: pane)
            if isFlipped { return frame }
            return CGRect(x: frame.minX, y: bounds.height - frame.maxY, width: frame.width, height: frame.height)
        }
        return PaneNavigation.neighbour(of: current, on: side, in: frames).map { panes[$0] }
    }

    private func moveFocus(by offset: Int) {
        let panes = self.panes
        guard !panes.isEmpty else { return }
        let current = focusedPane.flatMap { focused in panes.firstIndex { $0 === focused } } ?? 0
        focus(panes[(current + offset + panes.count) % panes.count])
    }

    /// Puts `view` where `old` was (or appends it) and makes it fill the container
    /// when the container is this view.
    private func place(_ view: NSView, in container: NSView, frame: NSRect, replacing old: NSView? = nil) {
        view.frame = frame
        if container === self {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
        }
        if let old {
            container.replaceSubview(old, with: view)
        } else {
            container.addSubview(view)
        }
    }

    private static func leaves(of view: NSView) -> [NSView] {
        guard let split = view as? PaneSplit else { return [view] }
        return split.arrangedSubviews.flatMap(leaves(of:))
    }

    private static func splits(in view: NSView) -> [PaneSplit] {
        guard let split = view as? PaneSplit else { return [] }
        return [split] + split.arrangedSubviews.flatMap(splits(in:))
    }

    private static func firstResponderCandidate(in view: NSView) -> NSView? {
        if view.acceptsFirstResponder { return view }
        for subview in view.subviews {
            if let candidate = firstResponderCandidate(in: subview) { return candidate }
        }
        return nil
    }
}

/// One node of the split tree: two panes or nested splits with a thin divider.
private final class PaneSplit: NSSplitView, NSSplitViewDelegate {
    /// Keeps a pane header and a few terminal rows visible when dragging a divider.
    private let minimumPaneLength = CGFloat(DesignTokens.Size.paneMin)
    var onDividerDragged: (() -> Void)?

    init(direction: SplitDirection) {
        super.init(frame: .zero)
        isVertical = direction == .right
        dividerStyle = .thin
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Share of the space the first half takes.
    var ratio: Double {
        get {
            let lengths = arrangedSubviews.map { isVertical ? $0.frame.width : $0.frame.height }
            guard lengths.count == 2, lengths[0] + lengths[1] > 0 else { return 0.5 }
            return lengths[0] / (lengths[0] + lengths[1])
        }
        set {
            let length = (isVertical ? bounds.width : bounds.height) - dividerThickness
            guard length > 0 else { return }
            setPosition(length * min(max(newValue, 0), 1), ofDividerAt: 0)
        }
    }

    // Clicks reach the split view itself only on the divider; super tracks the drag until mouse up.
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        onDividerDragged?()
    }

    override var dividerColor: NSColor {
        Theme.Color.borderDivider.nsColor
    }

    func splitView(
        _ splitView: NSSplitView,
        constrainMinCoordinate proposedMinimumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        proposedMinimumPosition + minimumPaneLength
    }

    func splitView(
        _ splitView: NSSplitView,
        constrainMaxCoordinate proposedMaximumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        proposedMaximumPosition - minimumPaneLength
    }
}
