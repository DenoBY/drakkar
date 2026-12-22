import DrakkarModel
import Foundation

/// A tab of the project's strip and the store of the place it is open in.
package struct PlaceTab {
    // swiftlint:disable:next whole_store_carried - carries the store of the tab's place
    package let store: ProjectStore
    package let tab: TabModel

    package init(store: ProjectStore, tab: TabModel) {
        self.store = store
        self.tab = tab
    }
}

/// The project's one tab strip: the open tabs of every place of its tab, in the order the sidebar lists their copies.
///
/// Each place keeps its own tabs and their order (``ProjectTabs/moveTab(_:to:)``); the strip only lines them up, so a
/// tab moves among the tabs of its copy in its own place.
package struct PlaceStrip {
    /// The tabs left to right.
    package let tabs: [PlaceTab]

    package init(tabs: [PlaceTab]) {
        self.tabs = tabs
    }

    /// The place of `tab` in the strip; `nil` when it is not in it.
    package func index(of tab: TabModel) -> Int? {
        tabs.firstIndex { $0.tab === tab }
    }

    /// The positions of the strip `tab` can be dragged to: those of the tabs of its group in its own place
    /// (``ProjectTabs/stripSpan(of:)``).
    package func span(of tab: TabModel) -> ClosedRange<Int>? {
        guard let index = index(of: tab) else { return nil }
        let store = tabs[index].store
        let open = store.openTabs
        guard let own = store.tabState.stripSpan(of: tab), own.upperBound < open.count,
            let first = self.index(of: open[own.lowerBound]), let last = self.index(of: open[own.upperBound])
        else { return nil }
        return first...last
    }

    /// Moves `tab` to `index` of the strip, kept within its group in its own place.
    package func move(_ tab: TabModel, to index: Int) {
        guard let span = span(of: tab), let at = self.index(of: tab) else { return }
        let store = tabs[at].store
        guard let own = store.tabState.stripSpan(of: tab) else { return }
        let target = min(max(index, span.lowerBound), span.upperBound)
        store.tabState.moveTab(tab, to: own.lowerBound + target - span.lowerBound)
    }
}

extension ProjectStore {
    /// The project's tab strip: the main checkouts' tabs of its places, then their workspaces' tabs, then their other
    /// tabs, this Mac's first in each part, as the sidebar lists YOUR BRANCH and WORKSPACES.
    package var strip: PlaceStrip {
        let group = placeGroup
        guard group.count > 1 else { return PlaceStrip(tabs: openTabs.map { PlaceTab(store: self, tab: $0) }) }
        let parts = group.map { store in
            (store: store, byPart: Dictionary(grouping: store.openTabs, by: store.stripPart))
        }
        let tabs = StripPart.allCases.flatMap { part in
            parts.flatMap { place in (place.byPart[part] ?? []).map { PlaceTab(store: place.store, tab: $0) } }
        }
        return PlaceStrip(tabs: tabs)
    }

    /// The tab of the strip with the id `id`, open in any place of the project's tab, with its place's store.
    package func stripTab(id: UUID) -> PlaceTab? {
        for store in placeGroup {
            if let tab = store.tab(id: id) { return PlaceTab(store: store, tab: tab) }
        }
        return nil
    }

    /// The most pressing thing the agents of every place of the project's tab did out of the user's sight: the ring of
    /// the project's tab.
    package var stripUnseenEvent: AgentStatus? {
        let events = placeGroup.compactMap(\.unseenEvent)
        return events.isEmpty ? nil : AgentStatus.rollup(events)
    }

    /// The most important status of the tabs of every place of the project's tab, `nil` while none is open: the dot
    /// of the project's tab and of the Workspaces item.
    package var stripStatus: AgentStatus? {
        let tabs = placeGroup.flatMap(\.tabs)
        return tabs.isEmpty ? nil : AgentStatus.rollup(tabs.map(\.status))
    }

    /// Shows the tab of `entry`: its place in the project's tab, the tab in front there.
    package func activate(_ entry: PlaceTab) {
        // The place first: showing it takes the mode the tab showed, and the tab's own activation then shows its panes.
        showPlace(entry.store)
        entry.store.tabState.activate(entry.tab)
    }

    /// The part of the strip `tab` goes in: the main checkout's terminal tabs, a workspace's, or the rest
    /// (``orderedTabs``).
    private func stripPart(_ tab: TabModel) -> StripPart {
        guard tab.content == .panes else { return .rest }
        if tab.workspacePath == main.path { return .main }
        return workspaces.contains { $0.path == tab.workspacePath } ? .workspaces : .rest
    }
}

/// The parts of the project's strip, in order.
private enum StripPart: CaseIterable {
    case main
    case workspaces
    case rest
}
