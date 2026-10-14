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
}

extension ProjectStore {
    /// True when the pane can leave its split for a new tab (⌃⌘T): its tab has other panes.
    package func canMoveToNewTab(_ pane: PaneModel) -> Bool {
        guard let source = tab(of: pane), source.content == .panes else { return false }
        return source.orderedPanes.count > 1
    }

    /// The open tabs the pane can join, in strip order: the other terminal tabs of its copy.
    ///
    /// A tab belongs to one copy (its sidebar row, Review and the status bar path follow it), so
    /// tabs of other copies never take the pane.
    package func moveTargets(for pane: PaneModel) -> [TabModel] {
        guard let source = tab(of: pane) else { return [] }
        return openTabs.filter { isMoveTarget($0, from: source) }
    }

    /// True when `pane` can go to `destination`.
    package func canMove(_ pane: PaneModel, to destination: PaneDestination) -> Bool {
        guard let source = tab(of: pane), source.content == .panes else { return false }
        switch destination {
        case .newTabAfter(let anchorID), .newTabBefore(let anchorID):
            guard source.orderedPanes.count > 1, let anchor = tab(id: anchorID) else { return false }
            return anchor.content == .panes && anchor.workspacePath == source.workspacePath
        case .tab(let targetID):
            return tab(id: targetID).map { isMoveTarget($0, from: source) } ?? false
        }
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
        guard canMove(pane, to: destination), let source = tab(of: pane) else { return nil }
        let target: TabModel
        switch destination {
        case .newTabAfter(let anchorID):
            target = newTab(with: pane, from: source, at: (tabs.firstIndex { $0.id == anchorID } ?? tabs.count - 1) + 1)
        case .newTabBefore(let anchorID):
            target = newTab(with: pane, from: source, at: tabs.firstIndex { $0.id == anchorID } ?? tabs.count)
        case .tab(let targetID):
            guard let existing = tab(id: targetID) else { return nil }
            target = existing
            if !source.remove(pane.id) { removeTab(source) }
            target.addRight(pane)
        }
        activate(target)
        return target
    }

    /// Takes the pane out of `source` into a new tab of the same copy at `index` of ``tabs``.
    ///
    /// The strip groups tabs by copy in the order of ``tabs``, so a place next to a tab of the same
    /// copy here is the same place in the strip.
    private func newTab(with pane: PaneModel, from source: TabModel, at index: Int) -> TabModel {
        let tab = TabModel(workspacePath: source.workspacePath)
        _ = source.remove(pane.id)
        tab.add(pane, beside: nil, axis: .sideBySide)
        tabs.insert(tab, at: index)
        return tab
    }

    private func isMoveTarget(_ candidate: TabModel, from source: TabModel) -> Bool {
        candidate !== source && candidate.isOpen && candidate.content == .panes
            && candidate.workspacePath == source.workspacePath
    }
}
