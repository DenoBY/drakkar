import DrakkarCore
import Foundation

/// Where a pane moved out of its split goes.
package enum PaneDestination: Sendable, Hashable {
    /// A new tab right after the tab with this id in the strip.
    case newTabAfter(UUID)
    /// A new tab right before the tab with this id in the strip.
    case newTabBefore(UUID)
    /// The right half of the tab with this id, full height.
    case tab(UUID)
    /// The bottom half of the tab with this id, full width.
    case tabBottom(UUID)
    /// Half of the pane with this id, on `edge`: that pane splits 50/50 there. The pane may be in
    /// the same tab or in another tab of the copy.
    case pane(UUID, PaneEdge)
}

extension ProjectTabs {
    /// True when the pane can leave its split for a new tab (⌃⌘T): its tab has other panes.
    package func canMoveToNewTab(_ pane: PaneModel) -> Bool {
        guard let source = model.tab(of: pane), source.content == .panes else { return false }
        return source.orderedPanes.count > 1
    }

    /// The open tabs the pane can join, in strip order: the other terminal tabs of its copy.
    ///
    /// A tab belongs to one copy (its sidebar row, Review and the status bar path follow it), so
    /// tabs of other copies never take the pane.
    package func moveTargets(for pane: PaneModel) -> [TabModel] {
        guard let source = model.tab(of: pane) else { return [] }
        return model.openTabs.filter { isMoveTarget($0, from: source) }
    }

    /// True when `pane` can go to `destination`.
    package func canMove(_ pane: PaneModel, to destination: PaneDestination) -> Bool {
        guard let source = model.tab(of: pane), source.content == .panes else { return false }
        switch destination {
        case .newTabAfter(let anchorID), .newTabBefore(let anchorID):
            guard source.orderedPanes.count > 1, let anchor = model.tab(id: anchorID) else { return false }
            return anchor.content == .panes && anchor.workspacePath == source.workspacePath
        case .tab(let targetID), .tabBottom(let targetID):
            return model.tab(id: targetID).map { isMoveTarget($0, from: source) } ?? false
        case .pane(let targetID, _):
            guard targetID != pane.id, let target = tab(ofPane: targetID) else { return false }
            return target === source || isMoveTarget(target, from: source)
        }
    }

    /// True when moving `pane` to `destination` would leave its tab laid out as it is.
    ///
    /// Split sizes aside: a drop beside a neighbour on the side the pane already takes. The drag
    /// treats such a place like the pane's own.
    package func isNoOp(_ pane: PaneModel, to destination: PaneDestination) -> Bool {
        guard case .pane(let targetID, let edge) = destination, let source = model.tab(of: pane),
            source.panes[targetID] != nil, let tree = source.tree, let rest = tree.removing(pane.id)
        else { return false }
        return rest.inserting(pane.id, at: edge, of: targetID).hasSameShape(as: tree)
    }

    /// True when moving `pane` to `destination` would lay its tab out as swapping it with the target
    /// pane does, split sizes aside.
    ///
    /// Two panes side by side: the target's far edge. The drag treats such an edge like the
    /// target's middle and swaps, so the sizes stay with the places.
    package func isSwap(_ pane: PaneModel, to destination: PaneDestination) -> Bool {
        guard case .pane(let targetID, let edge) = destination, let source = model.tab(of: pane),
            source.panes[targetID] != nil, let tree = source.tree, let rest = tree.removing(pane.id)
        else { return false }
        return rest.inserting(pane.id, at: edge, of: targetID).hasSameShape(as: tree.swapping(pane.id, targetID))
    }

    /// Moves a pane out of its split, keeping its terminal, process and session; the pane gets
    /// focus and its new tab becomes active.
    ///
    /// The panes left behind fill the old tab; a tab left without panes closes. There is no undo:
    /// moving back is another move.
    ///
    /// - Returns: The tab the pane is in now, `nil` when the move is not possible.
    @discardableResult
    package func move(_ pane: PaneModel, to destination: PaneDestination) -> TabModel? {
        guard canMove(pane, to: destination), let source = model.tab(of: pane),
            let target = place(pane, from: source, at: destination)
        else { return nil }
        if target !== source { dropQuestions(aboutPane: pane.id) }
        activate(target)
        return target
    }

    /// Takes the pane out of `source` and puts it at `destination`.
    ///
    /// - Returns: The tab the pane is in now, `nil` when the destination is gone.
    private func place(_ pane: PaneModel, from source: TabModel, at destination: PaneDestination) -> TabModel? {
        switch destination {
        case .newTabAfter(let anchorID):
            let anchor = model.tabs.firstIndex { $0.id == anchorID } ?? model.tabs.count - 1
            return newTab(with: pane, from: source, at: anchor + 1)
        case .newTabBefore(let anchorID):
            return newTab(with: pane, from: source, at: model.tabs.firstIndex { $0.id == anchorID } ?? model.tabs.count)
        case .tab(let targetID), .tabBottom(let targetID):
            guard let target = model.tab(id: targetID) else { return nil }
            let sourceStays = source.remove(pane.id)
            if case .tab = destination { target.addRight(pane) } else { target.addBelow(pane) }
            // Last: the host takes a pane that is in no tab meanwhile for closed.
            if !sourceStays { removeTab(source) }
            return target
        case .pane(let targetID, let edge):
            guard let target = tab(ofPane: targetID) else { return nil }
            // The target pane stays in `source` when it is the same tab, so it never empties then.
            let sourceStays = source.remove(pane.id)
            target.insert(pane, at: edge, of: targetID)
            if !sourceStays { removeTab(source) }
            return target
        }
    }

    /// True when `pane` and `other` can trade places: two panes of one tab, or of two terminal tabs
    /// of the same copy.
    package func canSwap(_ pane: PaneModel, with other: PaneModel) -> Bool {
        guard pane !== other, let source = model.tab(of: pane), source.content == .panes,
            let target = model.tab(of: other)
        else { return false }
        return target === source || isMoveTarget(target, from: source)
    }

    /// Puts `pane` where `other` is and `other` where `pane` was; the splits keep their sizes, so
    /// each pane takes the size of its new place.
    ///
    /// Terminals, processes and sessions stay. `pane` keeps focus and its tab becomes active.
    ///
    /// - Returns: The tab `pane` is in now, `nil` when the swap is not possible.
    @discardableResult
    package func swap(_ pane: PaneModel, with other: PaneModel) -> TabModel? {
        guard canSwap(pane, with: other), let source = model.tab(of: pane), let target = model.tab(of: other) else {
            return nil
        }
        if source === target {
            source.swap(pane.id, other.id)
        } else {
            source.replace(pane.id, with: other)
            target.replace(other.id, with: pane)
            dropQuestions(aboutPane: pane.id)
            dropQuestions(aboutPane: other.id)
        }
        target.focusedPaneID = pane.id
        activate(target)
        return target
    }

    /// Takes the pane out of `source` into a new tab of the same copy at `index` of ``ProjectModel/tabs``.
    ///
    /// The strip groups tabs by copy in the order of ``ProjectModel/tabs``, so a place next to a tab of the same
    /// copy here is the same place in the strip.
    private func newTab(with pane: PaneModel, from source: TabModel, at index: Int) -> TabModel {
        let tab = TabModel(workspacePath: source.workspacePath)
        _ = source.remove(pane.id)
        tab.add(pane, beside: nil, axis: .sideBySide)
        model.tabs.insert(tab, at: index)
        return tab
    }

    private func tab(ofPane id: UUID) -> TabModel? {
        model.tabs.first { $0.panes[id] != nil }
    }

    private func isMoveTarget(_ candidate: TabModel, from source: TabModel) -> Bool {
        candidate !== source && candidate.isOpen && candidate.content == .panes
            && candidate.workspacePath == source.workspacePath
    }
}
