import DrakkarModel
import Foundation

extension AgentCopies {
    /// The tab whose agent asked for the agent's copy `copy`, among the tabs of the copy it was made
    /// from: the one with the pane its marker names, else one with a pane on the session it names.
    ///
    /// The pane outlives `/clear`; the session is all older markers have. `nil` when no tab of the
    /// parent has either, such as after that tab closed. A copy another tab's agent reuses (such as
    /// `claude -w` with the same name) moves to that tab: the hook writes its pane and session into the marker.
    package func ownerTab(of copy: WorkspaceModel) -> TabModel? {
        guard let parentPath = copy.parentPath else { return nil }
        let candidates = model.tabs.filter { $0.workspacePath == parentPath && $0.content == .panes }
        let requester = copy.record.requester
        if let pane = requester.pane,
            let tab = candidates.first(where: { $0.orderedPanes.contains { $0.agentID == pane } })
        {
            return tab
        }
        guard let session = requester.session else { return nil }
        return candidates.first { $0.orderedPanes.contains { $0.sessionID == session } }
    }

    func nameMaker(ofUnmarked copy: WorkspaceModel) {
        guard case .agent = copy.kind, copy.record.requester == AgentRequester(), let app else { return }
        let key = PathKey.normalized(copy.path)
        if let session = app.preferencesApp.preferences(for: model.project.root).copySessions?[key] {
            copy.record.requester = AgentRequester(session: session)
        } else if let added = watch.madeAt(of: copy.path),
            let maker = app.subagentsApp.subagentActivity.worktreeAdds.onlyMaker(ofWorktreeAddedAt: added)
        {
            name(maker, asMakerOfUnmarked: copy)
        }
    }

    func followSession(ofPane pane: String, from old: String?, to session: String) {
        for copy in model.agentWorktrees.values.joined() where watch.entry(at: copy.path)?.marker == nil {
            let named = copy.record.requester
            let isRestored = named.pane == nil && named.session != nil && named.session == old
            guard named.pane == pane || isRestored else { continue }
            name(AgentRequester(pane: pane, session: session), asMakerOfUnmarked: copy)
        }
    }

    func forgetMakers(ofCopiesNotIn listed: Set<String>) {
        guard let app, let kept = app.preferencesApp.preferences(for: model.project.root).copySessions else { return }
        let present = kept.filter { listed.contains($0.key) }
        guard present.count < kept.count else { return }
        updatePreferences { $0.copySessions = present.isEmpty ? nil : present }
    }

    // Kept in the preferences, not in a marker: by a marker Drakkar removes a copy as its own.
    private func name(_ maker: AgentRequester, asMakerOfUnmarked copy: WorkspaceModel) {
        copy.record.requester = maker
        guard let session = maker.session else { return }
        let key = PathKey.normalized(copy.path)
        updatePreferences { $0.copySessions = ($0.copySessions ?? [:]).merging([key: session]) { _, new in new } }
    }

    private func updatePreferences(_ change: (inout ProjectPreferences) -> Void) {
        guard let app else { return }
        var entry = app.preferencesApp.preferences(for: model.project.root)
        change(&entry)
        app.preferencesApp.remember(entry)
    }

    /// The agents' copies one `⑂ N agent worktrees` row under `parentPath` lists: with `tab`, those its
    /// agent asked for; without, the others.
    ///
    /// Only a parent listed with a row per tab, several tabs and its folder there, splits its copies:
    /// under one with a single tab every copy is in its own row.
    package func agentWorktrees(under parentPath: URL, tab: UUID?) -> [WorkspaceModel] {
        let copies = (model.agentWorktrees[parentPath] ?? []) + groupCopies(under: parentPath)
        guard delegate?.listsTabRows(at: parentPath) == true else { return tab == nil ? copies : [] }
        return copies.filter { ownerTab(of: $0)?.id == tab }
    }
}
