import DrakkarModel
import Foundation

/// The titles of tabs and their agents: one title in the strip, the sidebar, Review's Send and the tab's menu.
///
/// A tab goes by the name the user gave it; a workspace's first agent tab by the workspace; any other by what its pane
/// runs: an agent's session (its rename, the title the agent gave it, its first prompt, else `New session`), a shell's
/// command while one runs, else `shell`. Two automatic titles of one copy that would read the same are numbered.
extension ProjectStore {
    /// The title of an agent's session that has nothing to call it by yet.
    package static let newSessionTitle = "New session"

    /// The title of a tab.
    package func title(of tab: TabModel) -> String {
        tab.customTitle ?? automaticTitle(of: tab)
    }

    /// The title of a tab without the name the user gave it: the one an empty Rename tab… gives back.
    package func automaticTitle(of tab: TabModel) -> String {
        if case .custom(let content) = tab.content { return files?.document(id: tab.id)?.name ?? content.title }
        // Its workspace is gone: the tab keeps the name it had.
        if let retirement = tab.retirement { return tab.titlePane?.sessionName ?? retirement.workspace }
        let workspace = workspace(of: tab)
        let own = tabs(for: workspace)
        if !workspace.isMain, tab === Self.workspaceTab(among: own) { return workspace.name }
        let title = paneTitle(of: tab)
        let before = own.prefix { $0 !== tab }.filter { isNumbered($0, among: own, of: workspace) }
        let same = before.count { paneTitle(of: $0) == title }
        return same == 0 ? title : "\(title) \(same + 1)"
    }

    /// `Fix login redirect…` of `Fix login redirect on expired session`: a title cut to `length` characters.
    package static func shortened(_ title: String, to length: Int = 20) -> String {
        guard title.count > length else { return title }
        var kept = String(title.prefix(length - 1))
        while kept.last?.isWhitespace == true { kept.removeLast() }
        return kept + "…"
    }

    /// The tooltip of a tab named after its workspace: the workspace and the session of its agent,
    /// `health-endpoint · Add /health endpoint`; `nil` for any other tab and before the session has a name.
    package func titleTip(of tab: TabModel) -> String? {
        guard tab.customTitle == nil, tab.retirement == nil, let name = tab.titlePane?.sessionName else { return nil }
        let workspace = workspace(of: tab)
        guard !workspace.isMain, tab === Self.workspaceTab(among: tabs(for: workspace)) else { return nil }
        return "\(workspace.name) · \(name)"
    }

    /// The title of an agent's pane, as Send and its menu name it: its tab's when the tab is named after it, else its
    /// session's.
    package func title(of pane: PaneModel) -> String {
        if let tab = tab(of: pane), tab.titlePane === pane { return title(of: tab) }
        return pane.sessionName ?? Self.newSessionTitle
    }

    /// The title a tab's pane gives it before a number tells two apart: the agent's session, the shell's command.
    private func paneTitle(of tab: TabModel) -> String {
        guard let pane = tab.titlePane else { return AgentKind.shell.name }
        guard pane.kind.isAgent else { return pane.runningCommand ?? AgentKind.shell.name }
        return pane.sessionName ?? Self.newSessionTitle
    }

    /// The tab of a workspace named after it: its first one with an agent, the one its task runs in.
    private static func workspaceTab(among tabs: [TabModel]) -> TabModel? {
        tabs.first { $0.agentPane != nil }
    }

    /// True for a tab of a copy whose title takes a number when another one reads the same: not one named by the user,
    /// nor the workspace's own.
    private func isNumbered(_ tab: TabModel, among tabs: [TabModel], of workspace: WorkspaceModel) -> Bool {
        tab.customTitle == nil && (workspace.isMain || tab !== Self.workspaceTab(among: tabs))
    }

    // MARK: - Reading the transcript

    /// Reads the title of the session of `pane` from its transcript after `event`, while the session has none: once its
    /// turn ends, Claude Code titles it; a resumed one has its title there already.
    func readSessionTitle(of pane: PaneModel, after event: AgentEvent) {
        guard event.subagentID == nil, event.endsTurn || event.resumesSession else { return }
        // A title the agent writes after the turn's end is read at the next one.
        guard pane.kind.isAgent, pane.sessionTitle == nil, pane.transcriptTitle == nil, pane.hasTranscript,
            let session = pane.sessionID
        else { return }
        let directory = pane.directory
        Task { [weak self, weak pane] in
            let title = await self?.services.sessions.title(ofSession: session, in: directory)
            // Re-check after await: the pane may have closed or gone on in another session.
            guard let pane, pane.sessionID == session else { return }
            pane.noteTitle(title)
        }
    }
}

extension PaneModel {
    /// Takes what the session's transcript calls it: a title, or the first prompt the pane did not see.
    func noteTitle(_ title: SessionTitle?) {
        guard let title, !title.text.isEmpty else { return }
        switch title.source {
        case .custom, .generated: transcriptTitle = title.text
        case .firstPrompt: if firstPrompt == nil { firstPrompt = title.text }
        case .none: break
        }
    }
}

extension AgentEvent {
    /// True for the start of a session the agent resumed: its transcript has what it is called.
    var resumesSession: Bool {
        if case .sessionStarted(.resume, _) = kind { return true }
        return false
    }
}
