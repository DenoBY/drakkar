import DrakkarModel
import Foundation

extension ProjectStore {
    /// The tab whose agent asked for the agent's copy `copy`, among the tabs of the copy it was made
    /// from: the one with the pane its marker names, else one with a pane on the session it names.
    ///
    /// The pane outlives `/clear`; the session is all older markers have. `nil` when no tab of the
    /// parent has either, such as after that tab closed. A copy another tab's agent reuses (such as
    /// `claude -w` with the same name) moves to that tab: the hook writes its pane and session into the marker.
    package func ownerTab(of copy: WorkspaceModel) -> TabModel? {
        guard let parentPath = copy.parentPath else { return nil }
        let candidates = tabs.filter { $0.workspacePath == parentPath && $0.content == .panes }
        let requester = copy.requester
        if let pane = requester.pane,
            let tab = candidates.first(where: { $0.orderedPanes.contains { $0.agentID == pane } })
        {
            return tab
        }
        guard let session = requester.session else { return nil }
        return candidates.first { $0.orderedPanes.contains { $0.sessionID == session } }
    }

    /// The agents' copies one `⑂ N agent worktrees` row under `parentPath` lists: with `tab`, those its
    /// agent asked for; without, the others.
    ///
    /// Only a parent listed with a row per tab, several tabs and its folder there, splits its copies:
    /// under one with a single tab every copy is in its own row.
    package func agentWorktrees(under parentPath: URL, tab: UUID?) -> [WorkspaceModel] {
        let copies = (agentWorktrees[parentPath] ?? []) + groupCopies(under: parentPath)
        guard listsTabRows(at: parentPath) else { return tab == nil ? copies : [] }
        return copies.filter { ownerTab(of: $0)?.id == tab }
    }

    /// When a listing first found `entry`, a subagent's copy in the agents folder without its marker yet; `nil`
    /// for any other entry, and for one the project's first listing finds.
    ///
    /// `worktree-create` writes the marker, which names the tab whose agent asked for the copy, right after
    /// `git worktree add`, and git lists the copy from the start of the add. Listed in between, its row would
    /// stand under its parent's own row and jump under its tab once the marker came: ``adopt(_:)`` leaves it
    /// out for up to ``markerWait`` from this moment. One found on opening the project is an earlier run's
    /// copy whose hook failed, and shows at once without an owner.
    ///
    /// - Parameters:
    ///   - entry: A worktree of the new listing.
    ///   - isKnown: True when the copy already has a model: it never leaves the lists again.
    ///   - firstListing: True for the project's first listing.
    /// - Returns: The moment its wait began; `nil` when the entry does not wait.
    func markerWaitStart(of entry: ClassifiedWorktree, isKnown: Bool, firstListing: Bool) -> ContinuousClock.Instant? {
        guard case .agent = entry.kind, entry.marker == nil, !isKnown, isInAgentsFolder(entry.worktree.path) else {
            return nil
        }
        let key = PathKey.normalized(entry.worktree.path)
        if let since = copiesAwaitingMarker[key] { return since }
        guard !firstListing else { return nil }
        // The listing after the wait shows the copy, marker or not, though no folder changes by then.
        let wait = markerWait
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            self?.scheduleRefresh()
        }
        return .now
    }

    /// True for a path in `<root>/<repository key>/agents/`, where only `worktree-create` puts copies.
    private func isInAgentsFolder(_ path: URL) -> Bool {
        guard let root = worktreeLayout?.root else { return false }
        let prefix = PathKey.normalized(root) + "/"
        let key = PathKey.normalized(path)
        guard key.hasPrefix(prefix) else { return false }
        let components = key.dropFirst(prefix.count).split(separator: "/")
        return components.count > 2 && components[1] == WorktreeLocation.agentsFolder
    }

    /// True when the sidebar lists the tabs of the copy at `path` in rows of their own: it has more
    /// than one and its folder is there.
    package func listsTabRows(at path: URL) -> Bool {
        guard let workspace = workspace(at: path), workspace.availability == .present else { return false }
        return tabs(for: workspace).count > 1
    }
}
