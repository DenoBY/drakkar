import AppKit
import DrakkarState

/// The panes of one tab in splits, following the tab's pane tree.
///
/// A split or a closed pane changes the existing `SplitView` in place, so divider positions stay;
/// new ratios only move the dividers; any other change of the tree builds the splits again. Dragged
/// dividers go back to the tree, which is saved with the tab.
final class TabContentView: FlippedView {
    let tab: TabModel
    private weak var project: ProjectStore?
    private let pool: TerminalPool
    private let hooks: WindowHooks
    /// Handles the pane headers: their menu and dragging a pane to a tab.
    weak var paneDelegate: PaneHeaderDelegate?
    private var splitView: SplitView?
    private var paneViews: [UUID: PaneView] = [:]
    private var builtTree: PaneTree?
    private var custom: NSView?
    private var shownContent: CustomTabContent?
    private var loop: ObservationLoop?

    init(tab: TabModel, project: ProjectStore, pool: TerminalPool, hooks: WindowHooks) {
        self.tab = tab
        self.project = project
        self.pool = pool
        self.hooks = hooks
        super.init(frame: .zero)
        wantsLayer = true
        // Opaque behind the translucent split dividers, so they read as one hairline.
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        loop = ObservationLoop { [weak self] in
            guard let self else { return }
            if case .custom(let content) = self.tab.content { showCustom(content) } else { reconcile() }
        }
    }

    /// Shows `content` in the view there, or in one of its kind in its place.
    private func showCustom(_ content: CustomTabContent) {
        guard let project, shownContent != content else { return }
        shownContent = content
        if (custom as? CustomTabView)?.show(content) == true { return }
        custom?.removeFromSuperview()
        let view = hooks.tabContent[content.kind]?(project, tab) ?? EmptyStateView(title: content.title)
        view.frame = bounds
        addSubview(view)
        custom = view
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Gives keyboard focus to the focused pane's terminal, or to the view of a custom tab, while the tab is shown.
    func focus() {
        if let custom = custom as? CustomTabView {
            if !isHiddenOrHasHiddenAncestor { custom.takeKeyboard() }
            return
        }
        guard !isHiddenOrHasHiddenAncestor, let pane = tab.focusedPane,
            let view = paneViews[pane.id]?.terminalView
        else { return }
        window?.makeFirstResponder(view)
    }

    /// Focuses the next (`1`) or previous (`-1`) pane, wrapping around.
    func moveFocus(by offset: Int) {
        if offset > 0 { splitView?.focusNext() } else { splitView?.focusPrevious() }
    }

    /// Focuses the pane adjacent on `side`.
    func focusNeighbour(on side: PaneSide) {
        splitView?.focusNeighbour(on: side)
    }

    /// Swaps the focused pane with its neighbour on `side`, focus moving with the pane.
    ///
    /// The neighbour is the pane ``focusNeighbour(on:)`` would focus; at the edge nothing happens.
    func swapNeighbour(on side: PaneSide) {
        guard let splitView, let focused = splitView.focusedPane as? PaneView,
            let neighbour = splitView.neighbour(of: focused, on: side) as? PaneView
        else { return }
        project?.tabState.swap(focused.pane, with: neighbour.pane)
    }

    /// The pane view under `windowPoint`, while this tab is shown.
    func paneView(at windowPoint: NSPoint) -> PaneView? {
        guard let splitView, !isHiddenOrHasHiddenAncestor else { return nil }
        return splitView.panes.lazy.compactMap { $0 as? PaneView }.first {
            $0.convert($0.bounds, to: nil).contains(windowPoint)
        }
    }

    override func layout() {
        super.layout()
        // Splits are built at a real size: dividers placed in a zero-sized view stay collapsed.
        if tab.tree != builtTree, !bounds.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.reconcile() }
        }
        splitView?.frame = bounds
        custom?.frame = bounds
    }

    /// The view of a pane once it is built.
    func existingPaneView(_ id: UUID) -> PaneView? {
        paneViews[id]
    }

    private func paneView(_ id: UUID) -> PaneView? {
        if let view = paneViews[id] { return view }
        guard let pane = tab.panes[id], let project else { return nil }
        let view = PaneView(pane: pane, tab: tab, project: project, pool: pool, hooks: hooks)
        view.delegate = paneDelegate
        paneViews[id] = view
        return view
    }

    private func reconcile() {
        let tree = tab.tree
        guard tree != builtTree, !bounds.isEmpty else { return }
        // A pane moved into a new split leaves the window and takes its focus back, which reports it
        // focused again; the pane the tab chose, such as the new pane of Split right, stays focused.
        let chosen = tab.focusedPaneID
        defer {
            builtTree = tree
            if let chosen, tab.panes[chosen] != nil { tab.focusedPaneID = chosen }
            // Panes are built after the first layout, so the focus asked for when the tab was
            // shown found no terminal yet; a visible tab focuses its pane once it exists, unless a
            // menu or dialog opened meanwhile has the keyboard.
            if let window, OverlayHost.of(window)?.isPresenting != true { focus() }
        }
        guard let tree else {
            splitView?.removeFromSuperview()
            splitView = nil
            paneViews.removeAll()
            return
        }
        if let old = builtTree, let splitView {
            if old.withRatios(tree.ratios) == tree {
                applyRatios(of: tree, to: splitView)
                return
            }
            if applyIncrementally(from: old, to: tree, in: splitView) { return }
        }
        rebuild(tree)
    }

    /// Moves the dividers to the tree's ratios, unless they are there already (the user dragged them).
    private func applyRatios(of tree: PaneTree, to splitView: SplitView) {
        let shown = splitView.ratios
        let wanted = tree.ratios
        let tolerance = 0.001
        guard shown.count != wanted.count || zip(shown, wanted).contains(where: { abs($0 - $1) > tolerance })
        else { return }
        splitView.setRatios(wanted)
    }

    /// Applies one added or one removed pane to the existing splits; false when the change is bigger.
    private func applyIncrementally(from old: PaneTree, to new: PaneTree, in splitView: SplitView) -> Bool {
        let oldLeaves = Set(old.leaves)
        let newLeaves = Set(new.leaves)
        let added = newLeaves.subtracting(oldLeaves)
        let removed = oldLeaves.subtracting(newLeaves)
        if added.count == 1, removed.isEmpty, let id = added.first {
            for target in old.leaves {
                for axis in [SplitAxis.sideBySide, .stacked] where old.inserting(id, beside: target, axis: axis) == new
                {
                    guard let targetView = paneViews[target], let newView = paneView(id) else { return false }
                    splitView.split(
                        targetView,
                        direction: axis == .sideBySide ? .right : .down,
                        adding: newView,
                        focusing: false
                    )
                    return true
                }
            }
            return false
        }
        if removed.count == 1, added.isEmpty, let id = removed.first, old.removing(id) == new,
            let view = paneViews[id]
        {
            splitView.remove(view)
            paneViews[id] = nil
            focus()
            return true
        }
        return false
    }

    private func rebuild(_ tree: PaneTree) {
        splitView?.removeFromSuperview()
        let alive = Set(tree.leaves)
        paneViews = paneViews.filter { alive.contains($0.key) }
        guard let first = paneView(tree.firstLeaf) else { return }
        let splitView = SplitView(pane: first)
        splitView.frame = bounds
        splitView.onRatiosChange = { [weak self] ratios in
            guard let self else { return }
            self.project?.tabState.setSplitRatios(ratios, in: self.tab)
        }
        addSubview(splitView)
        self.splitView = splitView
        build(tree, anchor: first, in: splitView)
        splitView.setRatios(tree.ratios)
    }

    /// Splits `anchor`, which stands for the first leaf of `node`, until it holds the whole subtree.
    private func build(_ node: PaneTree, anchor: PaneView, in splitView: SplitView) {
        guard case .split(let axis, _, let first, let second) = node,
            let secondAnchor = paneView(second.firstLeaf)
        else { return }
        splitView.split(anchor, direction: axis == .sideBySide ? .right : .down, adding: secondAnchor, focusing: false)
        build(first, anchor: anchor, in: splitView)
        build(second, anchor: secondAnchor, in: splitView)
    }
}
