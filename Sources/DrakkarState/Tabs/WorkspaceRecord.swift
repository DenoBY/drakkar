import DrakkarModel
import Foundation
import Observation

@Observable
package final class WorkspaceRecord {
    /// The id of its own marker, `nil` until the inventory lists it.
    var id: UUID?
    /// The branch its marker says it was made on, `nil` without a marker.
    package internal(set) var branch: String?
    /// The workspace its marker says it was made from, listed or gone; `nil` for one made from the
    /// main checkout.
    package private(set) var parent: URL?
    /// The marker id of the workspace it was made from; `nil` for one made from the main checkout or
    /// before markers kept it.
    private(set) var parentID: UUID?
    /// The branch of the parent when the workspace was made.
    package private(set) var parentBranch: String?
    /// What the workspace was made to do.
    package private(set) var task: String?
    /// Who asked for the workspace; the user for any other copy.
    package internal(set) var createdBy: WorkspaceCreator = .user
    /// The agent that asked for the child workspace or copy, from its marker or its creation.
    var requester = AgentRequester()
    /// True once it came back from the trash: Drakkar no longer removes it by itself when it is merged.
    private(set) var cameBackFromTrash = false
    /// The workspace of a folder of several repositories the copy is, or is a project of
    /// (``WorkspaceGroup/id``); `nil` for any other copy.
    package internal(set) var groupID: UUID?
    /// The workspace's block of ports; `nil` for the main checkout and other copies.
    ///
    /// For a workspace of several repositories and its projects' worktrees, the workspace's whole block, as
    /// its folder's panes get it: each project's own ten stays in its marker, for its setup and teardown.
    package private(set) var ports: PortBlock?

    func update(marker: DrakkarWorktreeMarker) {
        // A subagent's copy of a project of such a workspace names it too, but is no project of it.
        let group = marker.createdBy == .subagent ? nil : marker.groupID
        if groupID != group { groupID = group }
        if let block = marker.groupPorts ?? marker.ports { update(ports: block) }
        if id != marker.id { id = marker.id }
        if branch != marker.branch { branch = marker.branch }
        if parentID != marker.parentID { parentID = marker.parentID }
        if cameBackFromTrash != marker.cameBackFromTrash { cameBackFromTrash = marker.cameBackFromTrash }
        update(origin: WorkspaceOrigin(marker: marker))
    }

    /// Takes the block of ports its marker holds, or was just given.
    func update(ports: PortBlock?) {
        if self.ports != ports { self.ports = ports }
    }

    /// Takes where the workspace came from, as its marker or its creation says.
    func update(origin: WorkspaceOrigin) {
        if parent != origin.parent { parent = origin.parent }
        if parentBranch != origin.parentBranch { parentBranch = origin.parentBranch }
        if task != origin.task { task = origin.task }
        if createdBy != origin.createdBy { createdBy = origin.createdBy }
        if requester != origin.requester { requester = origin.requester }
    }
}

/// The agent that asked for a child workspace or a subagent's copy, as the marker names it.
package struct AgentRequester: Sendable, Hashable {
    /// Its pane's ``PaneModel/agentID``; markers written before Drakkar recorded it have none.
    package var pane: String?
    /// Its session when it asked; after a relaunch the pane has another id while the resumed session
    /// keeps this one. `/clear` starts another session in the same pane, which a child workspace's
    /// marker follows and an agent's copy's does not.
    package var session: String?

    package init(pane: String? = nil, session: String? = nil) {
        self.pane = pane
        self.session = session
    }
}
