import DrakkarModel
import Foundation

@MainActor
package protocol LocalForegrounds: AnyObject {
    /// Returns what runs in the terminal of the pane `id` on this Mac; `.prompt` without one.
    func localForeground(ofPane id: UUID) -> PaneForeground
}

/// What runs in front of the panes' shells, and the closes that ask about it first: a server's session as its host
/// tells now, the terminals of this Mac at once.
@MainActor
package final class PaneForegrounds {
    /// What runs in front of each server session's shell as its host last told, by pane.
    private var servers: [UUID: PaneForeground] = [:]
    private weak var local: (any LocalForegrounds)?

    package init(local: any LocalForegrounds) {
        self.local = local
    }

    package func keep(_ alive: Set<UUID>) {
        servers = servers.filter { alive.contains($0.key) }
    }

    /// Returns what runs in the terminal of the focused pane as known now: a server's session as its host last told.
    package func ofFocusedPane(in project: ProjectStore) -> PaneForeground {
        guard let pane = project.activeTab?.focusedPane else { return .prompt }
        return foreground(of: pane)
    }

    /// Returns what runs in the terminals of the panes of `tabs` as known now: a server's session as its host last
    /// told.
    ///
    /// - Parameters:
    ///   - tabs: The tabs.
    ///   - unasked: What a server's session counts as while its host was not asked yet: nothing runs for words that
    ///     only tell whether a close asks, a program of no name for what keeps a workspace from going.
    /// - Returns: The foregrounds, by pane.
    package func known(in tabs: [TabModel], unasked: PaneForeground = .prompt) -> [UUID: PaneForeground] {
        var foregrounds: [UUID: PaneForeground] = [:]
        for pane in tabs.flatMap(\.orderedPanes) {
            foregrounds[pane.id] = foreground(of: pane, unasked: unasked)
        }
        return foregrounds
    }

    /// Asks what runs in the terminal of the focused pane, a server's session as its host tells now, then has ⌘W close
    /// it, asking first when a program runs; nothing when the focus moved, or a question came up, while the host
    /// answered.
    package func closeFocusedPane(in project: ProjectStore) {
        guard let pane = project.activeTab?.focusedPane, pane.serverSession != nil else {
            project.tabState.requestCloseFocusedPane(ofFocusedPane(in: project))
            return
        }
        Task { [weak self, weak project, weak pane] in
            guard let self, let pane else { return }
            let foreground = await self.ask(about: [pane])[pane.id] ?? .prompt
            // Re-check after await: the answer is about this pane only.
            guard let project, project.dialog == nil, project.activeTab?.focusedPane === pane else { return }
            project.tabState.requestCloseFocusedPane(foreground)
        }
    }

    /// Asks what runs in the panes of `tab`, the sessions on servers as their hosts tell now, then has × or Close tab
    /// close it in `store`, asking first when programs run; nothing when it closed, or a question came up, meanwhile.
    package func closeTab(_ tab: TabModel, in store: ProjectStore, then: @escaping () -> Void = {}) {
        guard tab.orderedPanes.contains(where: { $0.serverSession != nil }) else {
            store.tabState.requestClose(tab, foregrounds: known(in: [tab]))
            then()
            return
        }
        Task { [weak self, weak store, weak tab] in
            guard let self, let tab else { return }
            let foregrounds = await self.ask(about: tab.orderedPanes)
            // Re-check after await: a second click may have closed it already.
            guard let store, store.dialog == nil, store.tab(id: tab.id) === tab else { return }
            store.tabState.requestClose(tab, foregrounds: foregrounds)
            then()
        }
    }

    /// Asks what runs in the tabs of the strip of `project`, the sessions on servers as their hosts tell now, then
    /// closes the others than `tab`; nothing when the strip changed meanwhile, as a tab opened then is not asked about.
    package func closeOtherTabs(than tab: TabModel, in project: ProjectStore) {
        let tabs = project.strip.tabs.map(\.tab)
        guard tabs.flatMap(\.orderedPanes).contains(where: { $0.serverSession != nil }) else {
            project.tabState.closeOtherTabs(than: tab, foregrounds: known(in: tabs))
            return
        }
        Task { [weak self, weak project] in
            guard let self else { return }
            let foregrounds = await self.ask(about: tabs.flatMap(\.orderedPanes))
            // Re-check after await: the answers are about these tabs only.
            guard let project, project.dialog == nil,
                project.strip.tabs.map(\.tab.id) == tabs.map(\.id)
            else { return }
            project.tabState.closeOtherTabs(than: tab, foregrounds: foregrounds)
        }
    }

    private func ask(about panes: [PaneModel]) async -> [UUID: PaneForeground] {
        var foregrounds: [UUID: PaneForeground] = [:]
        var sessions: [UUID: ServerSession] = [:]
        for pane in panes {
            if let session = pane.serverSession {
                sessions[pane.id] = session
            } else {
                foregrounds[pane.id] = foreground(of: pane)
            }
        }
        let told = await withTaskGroup(of: (UUID, PaneForeground?).self) { group in
            for (id, session) in sessions { group.addTask { (id, await session.foreground()) } }
            var told: [UUID: PaneForeground?] = [:]
            for await (id, foreground) in group { told[id] = foreground }
            return told
        }
        for (id, foreground) in told {
            // A host that did not answer leaves nothing known: the close does not ask about what it can't name.
            servers[id] = foreground
            foregrounds[id] = foreground ?? .prompt
        }
        return foregrounds
    }

    private func foreground(of pane: PaneModel, unasked: PaneForeground = .prompt) -> PaneForeground {
        // The surface of a server's session runs the helper that shows it, which is no program of the user's.
        if pane.serverSession != nil { return servers[pane.id] ?? unasked }
        return local?.localForeground(ofPane: pane.id) ?? .prompt
    }
}
