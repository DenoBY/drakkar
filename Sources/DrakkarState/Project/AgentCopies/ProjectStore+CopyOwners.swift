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

    /// True when the sidebar lists the tabs of the copy at `path` in rows of their own: it has more
    /// than one and its folder is there.
    package func listsTabRows(at path: URL) -> Bool {
        guard let workspace = workspace(at: path), workspace.availability == .present else { return false }
        return tabs(for: workspace).count > 1
    }
}
