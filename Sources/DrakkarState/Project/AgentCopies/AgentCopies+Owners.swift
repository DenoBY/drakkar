import DrakkarModel
import Foundation

extension AgentCopies {
    /// The tab whose agent asked for the agent's copy `copy` (``AgentRequester/holder(among:)``), among the tabs of
    /// the copy it was made from; `nil` when that agent is in none of them, such as after its tab closed.
    ///
    /// A copy another tab's agent reuses (such as `claude -w` with the same name) moves to that tab: the hook writes
    /// its pane and session into the marker.
    package func ownerTab(of copy: WorkspaceModel) -> TabModel? {
        guard let parentPath = copy.parentPath else { return nil }
        let candidates = model.tabs.filter { $0.workspacePath == parentPath && $0.content == .panes }
        let open = candidates.flatMap(\.orderedPanes).map(\.openAgent)
        guard let holder = copy.record.requester.holder(among: open) else { return nil }
        return candidates.first { $0.orderedPanes.contains { $0.agentID == holder } }
    }

    func nameMaker(ofUnmarked copy: WorkspaceModel) {
        guard case .agent = copy.kind, copy.record.requester == AgentRequester() else { return }
        if let session = keptSession(ofUnmarkedAt: copy.path) {
            copy.record.requester = AgentRequester(session: session)
        } else if let maker = heardMaker(ofUnmarkedAt: copy.path) {
            name(maker, asMakerOfUnmarked: copy)
        }
    }

    private func keptSession(ofUnmarkedAt path: URL) -> String? {
        app?.preferencesApp.preferences(for: model.project.root).copySessions?[PathKey.normalized(path)]
    }

    private func heardMaker(ofUnmarkedAt path: URL) -> AgentRequester? {
        guard let app, let added = watch.madeAt(of: path) else { return nil }
        return app.subagentsApp.subagentActivity.worktreeAdds.onlyMaker(ofWorktreeAddedAt: added)
    }

    func claimByHeardCommand(_ entry: ClassifiedWorktree, known copy: WorkspaceModel?) -> (
        kind: WorktreeKind, parent: URL
    )? {
        guard entry.kind == .external, entry.marker == nil else { return nil }
        if let copy, case .agent = copy.kind, let parent = copy.parentPath { return (copy.kind, parent) }
        let path = entry.worktree.path
        guard
            let maker = keptSession(ofUnmarkedAt: path).map({ AgentRequester(session: $0) })
                ?? heardMaker(ofUnmarkedAt: path)
        else { return nil }
        let tabs = model.tabs.filter { $0.content == .panes }
        guard let holder = maker.holder(among: tabs.flatMap(\.orderedPanes).map(\.openAgent)),
            let tab = tabs.first(where: { $0.orderedPanes.contains { $0.agentID == holder } }),
            let pane = tab.orderedPanes.first(where: { $0.agentID == holder }),
            let convention = model.services.agents[pane.kind]?.worktrees
        else { return nil }
        let owner = AgentWorktreeOwner(
            agent: convention.id,
            displayName: convention.displayName,
            locksCopies: convention.locksCopies
        )
        return (.agent(owner), tab.workspacePath)
    }

    func followSession(ofPane pane: String, from old: String, to session: String, among open: [OpenAgent]) {
        for copy in model.agentWorktrees.values.joined() where watch.entry(at: copy.path)?.marker == nil {
            let named = copy.record.requester
            let moved = named.following(pane: pane, from: old, to: session, among: open)
            if moved != named { name(moved, asMakerOfUnmarked: copy) }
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
        guard let session = maker.standIn?.session ?? maker.session else { return }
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
