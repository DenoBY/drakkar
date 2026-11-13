import DrakkarModel
import Foundation

/// A workspace of a folder of several repositories that was just created.
package struct CreatedGroup: Sendable, Hashable {
    package var name: String
    package var branch: String
    /// The workspace's folder, where its agent runs.
    package var folder: URL
    /// The workspace's block of ports, ten for each project of the folder, as the projects' markers keep it;
    /// `nil` when none was free.
    package var ports: PortBlock?
    /// The workspace's folder, with the root's files that failed to come along; it runs no setup.
    package var root: CreatedWorkspace
    /// Every chosen project but the root's own, with its ten ports and what its copy did, in the order added;
    /// none ran its setup yet.
    package var members: [CreatedWorkspace]

    package init(
        name: String,
        branch: String,
        folder: URL,
        ports: PortBlock?,
        root: CreatedWorkspace,
        members: [CreatedWorkspace]
    ) {
        self.name = name
        self.branch = branch
        self.folder = folder
        self.ports = ports
        self.root = root
        self.members = members
    }
}

extension CreatedGroup {
    /// The workspace its machine made, before any setup ran.
    package init(_ prepared: PreparedGroup) {
        self.init(
            name: prepared.name,
            branch: prepared.branch,
            folder: prepared.folder,
            ports: prepared.ports,
            root: CreatedWorkspace(prepared.root),
            members: prepared.members.map(CreatedWorkspace.init)
        )
    }
}
