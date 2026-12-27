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

    /// Returns what runs in the terminals as known now, by pane: a server's session as its host last told.
    ///
    /// A server's session whose host was not asked yet counts as `unasked`: nothing runs for words that only tell
    /// whether a close asks, a program of no name for what keeps a workspace from going.
    package func known(in panes: [PaneModel], unasked: PaneForeground = .prompt) -> [UUID: PaneForeground] {
        var foregrounds: [UUID: PaneForeground] = [:]
        for pane in panes { foregrounds[pane.id] = foreground(of: pane, unasked: unasked) }
        return foregrounds
    }

    package func known(in tabs: [TabModel], unasked: PaneForeground = .prompt) -> [UUID: PaneForeground] {
        known(in: tabs.flatMap(\.orderedPanes), unasked: unasked)
    }

    /// Calls `then` at once when every terminal is on this Mac, else after the servers' hosts answered.
    ///
    /// With `hasWaited` the panes may have closed, or a question come up, meanwhile: `then` checks that first.
    package func ask(
        about panes: [PaneModel],
        then: @escaping (_ foregrounds: [UUID: PaneForeground], _ hasWaited: Bool) -> Void
    ) {
        guard panes.contains(where: { $0.serverSession != nil }) else {
            then(known(in: panes), false)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            then(await self.told(of: panes), true)
        }
    }

    /// Asks what runs in the terminal of the focused pane, a server's session as its host tells now, then has ⌘W close
    /// it, asking first when a program runs; nothing when the tabs are not on screen, or when the focus moved, or a
    /// question came up, while the host answered.
    package func closeFocusedPane(in project: ProjectStore) {
        guard project.viewState.showsTabs else { return }
        guard let pane = project.activeTab?.focusedPane else {
            project.tabState.requestCloseFocusedPane(.prompt)
            return
        }
        ask(about: [pane]) { [weak project, id = pane.id] foregrounds, hasWaited in
            guard let project, project.viewState.showsTabs else { return }
            if hasWaited, project.dialog != nil || project.activeTab?.focusedPane?.id != id { return }
            project.tabState.requestCloseFocusedPane(foregrounds[id] ?? .prompt)
        }
    }

    /// Asks what runs in the panes of `tab`, the sessions on servers as their hosts tell now, then has × or Close tab
    /// close it in `store`, asking first when programs run; nothing when it closed, or a question came up, meanwhile.
    package func closeTab(_ tab: TabModel, in store: ProjectStore, then: @escaping () -> Void = {}) {
        ask(about: tab.orderedPanes) { [weak store, weak tab] foregrounds, hasWaited in
            guard let store, let tab else { return }
            // A second click may have closed it already.
            if hasWaited, store.dialog != nil || store.tab(id: tab.id) !== tab { return }
            store.tabState.requestClose(tab, foregrounds: foregrounds)
            then()
        }
    }

    /// Asks what runs in the tabs of the strip of `project`, the sessions on servers as their hosts tell now, then
    /// closes the others than `tab`; nothing when the strip changed meanwhile, as a tab opened then is not asked about.
    package func closeOtherTabs(than tab: TabModel, in project: ProjectStore) {
        let tabs = project.strip.tabs.map(\.tab)
        ask(about: tabs.flatMap(\.orderedPanes)) { [weak project] foregrounds, hasWaited in
            guard let project else { return }
            if hasWaited, project.dialog != nil || project.strip.tabs.map(\.tab.id) != tabs.map(\.id) { return }
            project.tabState.closeOtherTabs(than: tab, foregrounds: foregrounds)
        }
    }

    private func told(of panes: [PaneModel]) async -> [UUID: PaneForeground] {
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

extension TabPrograms {
    /// `nil` when no program runs in front of a shell.
    package init?(
        tabID: UUID,
        panes: [PaneModel],
        foregrounds: [UUID: PaneForeground],
        commandLines: any ProcessCommandLines
    ) {
        self.init(tabID: tabID, names: [], unnamed: 0)
        for pane in panes where pane.kind == .shell || pane.isInShell {
            guard let program = ShellProgram(foregrounds[pane.id], commandLines: commandLines) else { continue }
            if let name = program.name { names.append(name) } else { unnamed += 1 }
        }
        if names.isEmpty && unnamed == 0 { return nil }
    }
}

struct ShellProgram {
    /// Its command line; `nil` when it can't be read, or the shell itself runs a builtin, a loop or a function.
    let name: String?

    /// `nil` while the shell waits at its prompt.
    init?(_ foreground: PaneForeground?, commandLines: any ProcessCommandLines) {
        switch foreground {
        case .program(let pid?) where !commandLines.isSessionShell(pid):
            name = commandLines.arguments(of: pid).flatMap { ProcessArguments.commandLine($0) }
        case .program: name = nil
        case .serverProgram(let line): name = line
        case .prompt, nil: return nil
        }
    }
}
