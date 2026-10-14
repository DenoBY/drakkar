import DrakkarCore
import DrakkarServices
import Foundation
import Observation

/// What a tab shows.
package enum TabContent: Sendable, Hashable {
    /// Terminal panes in splits.
    case panes
    /// A view another part of the app provides, such as a commit diff or all sessions.
    case custom(CustomTabContent)
}

/// A tab whose view comes from a provider registered by kind.
///
/// Opening the same kind and key again switches to the open tab instead of adding one.
package struct CustomTabContent: Sendable, Hashable {
    /// Which provider draws the tab, such as `commit-diff`.
    package var kind: String
    /// What it shows, such as a commit hash and path.
    package var key: String
    package var title: String
    /// Glyph before the title.
    package var glyph: String

    package init(kind: String, key: String, title: String, glyph: String = "") {
        self.kind = kind
        self.key = key
        self.title = title
        self.glyph = glyph
    }
}

/// A tab of the project: panes in one working copy, split into a tree.
@Observable
package final class TabModel: Identifiable {
    package let id: UUID
    /// The working copy the tab's panes run in: the project root or a worktree.
    package let workspacePath: URL
    package let content: TabContent
    /// Title the user gave the tab with Rename.
    package internal(set) var customTitle: String?
    package internal(set) var tree: PaneTree?
    package internal(set) var panes: [UUID: PaneModel] = [:]
    /// The pane with keyboard focus; the UI reports it.
    package var focusedPaneID: UUID?
    /// False after "Keep running in the background": the tab left the strip, its panes still run.
    package internal(set) var isOpen = true

    init(id: UUID = UUID(), workspacePath: URL, content: TabContent = .panes) {
        self.id = id
        self.workspacePath = workspacePath
        self.content = content
    }

    /// Panes top-left to bottom-right.
    package var orderedPanes: [PaneModel] {
        tree?.leaves.compactMap { panes[$0] } ?? []
    }

    /// The pane that has focus, or the first one.
    package var focusedPane: PaneModel? {
        focusedPaneID.flatMap { panes[$0] } ?? orderedPanes.first
    }

    /// The most important status of the tab's panes.
    package var status: AgentStatus {
        AgentStatus.rollup(orderedPanes.map(\.displayStatus))
    }

    /// True when closing would interrupt an agent that works or waits for an answer.
    package var isBusy: Bool {
        orderedPanes.contains { $0.kind == .claude && $0.displayStatus.isBusy }
    }

    /// What the first pane runs: the tab's glyph.
    package var primaryKind: AgentKind {
        orderedPanes.first?.kind ?? .shell
    }

    /// The agent pane with the most important status, which the tab row shows; the first on a tie.
    package var statusPane: PaneModel? {
        let agents = orderedPanes.filter { $0.kind == .claude }
        let worst = AgentStatus.rollup(agents.map(\.displayStatus))
        return agents.first { $0.displayStatus.rollupRank == worst.rollupRank }
    }

    /// The first agent pane, whose status and session the tab shows.
    package var agentPane: PaneModel? {
        orderedPanes.first { $0.kind == .claude }
    }

    func add(_ pane: PaneModel, beside target: UUID?, axis: SplitAxis) {
        panes[pane.id] = pane
        if let tree, let target {
            self.tree = tree.inserting(pane.id, beside: target, axis: axis)
        } else if let tree {
            self.tree = tree.inserting(pane.id, beside: tree.leaves.last ?? tree.firstLeaf, axis: axis)
        } else {
            tree = .pane(pane.id)
        }
        focusedPaneID = pane.id
    }

    /// Puts a pane in the right half of the tab, the panes it had staying on the left.
    func addRight(_ pane: PaneModel) {
        panes[pane.id] = pane
        tree = tree?.addingRight(pane.id) ?? .pane(pane.id)
        focusedPaneID = pane.id
    }

    /// Puts a pane in the bottom half of the tab, the panes it had staying on top.
    func addBelow(_ pane: PaneModel) {
        panes[pane.id] = pane
        tree = tree?.addingBelow(pane.id) ?? .pane(pane.id)
        focusedPaneID = pane.id
    }

    /// Splits pane `target` 50/50 and puts `pane` in the half on `edge`.
    func insert(_ pane: PaneModel, at edge: PaneEdge, of target: UUID) {
        panes[pane.id] = pane
        tree = tree?.inserting(pane.id, at: edge, of: target) ?? .pane(pane.id)
        focusedPaneID = pane.id
    }

    /// Swaps two panes of this tab in place.
    func swap(_ one: UUID, _ other: UUID) {
        tree = tree?.swapping(one, other)
    }

    /// Puts `pane` where pane `old` was; `old` leaves the tab.
    func replace(_ old: UUID, with pane: PaneModel) {
        panes[old] = nil
        panes[pane.id] = pane
        tree = tree?.replacing(old, with: pane.id)
        if focusedPaneID == old { focusedPaneID = pane.id }
    }

    /// Removes a pane; returns false when the tab has no panes left.
    func remove(_ paneID: UUID) -> Bool {
        panes[paneID] = nil
        tree = tree?.removing(paneID)
        if focusedPaneID == paneID { focusedPaneID = tree?.firstLeaf }
        return tree != nil
    }

    func setOpen(_ open: Bool) {
        isOpen = open
    }

    func rename(_ title: String?) {
        customTitle = title
    }
}

/// A working copy shown in the sidebar: the project's own checkout or a workspace worktree.
@Observable
package final class WorkspaceModel: Identifiable {
    package var id: URL { path }
    package let path: URL
    /// True for the project's own checkout (YOUR BRANCH or YOUR FOLDER).
    package let isMain: Bool
    /// Branch checked out there.
    package internal(set) var branch: String?
    /// Folder name, `ws-N` for workspaces.
    package internal(set) var folderName: String
    /// Name the user gave it with Rename; the branch and folder keep theirs.
    package internal(set) var displayName: String?
    /// Lines added and removed: uncommitted for the main checkout, since the fork for a workspace.
    package internal(set) var additions = 0
    package internal(set) var deletions = 0
    /// The agent the user stopped from the close dialog; the row says `claude · stopped`.
    package internal(set) var stoppedAgent: AgentKind?
    /// Tip of the branch when Review merged it into the main branch; cleared once the branch moves on.
    package internal(set) var mergedTip: String?
    /// What ran in the workspace's last tab, to start it again on click.
    var lastAgent: AgentKind?
    var lastSessionID: String?

    init(path: URL, isMain: Bool, branch: String?, folderName: String) {
        self.path = path
        self.isMain = isMain
        self.branch = branch
        self.folderName = folderName
    }

    /// The name in the sidebar and on its tab.
    package var name: String {
        displayName ?? folderName
    }

    func update(branch: String?) {
        if self.branch != branch { self.branch = branch }
    }

    func update(additions: Int, deletions: Int) {
        if self.additions != additions { self.additions = additions }
        if self.deletions != deletions { self.deletions = deletions }
    }

    func rename(_ name: String?) {
        displayName = name
    }

    /// True after a merge into the main branch, while the branch has nothing new: the row says "merged".
    package var isMerged: Bool {
        mergedTip != nil
    }

    func markMerged(tip: String?) {
        mergedTip = tip
    }

    func markStopped(_ agent: AgentKind?) {
        stoppedAgent = agent
    }
}
