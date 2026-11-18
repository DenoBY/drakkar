import DrakkarModel
import Foundation

/// A project the user moved to the Trash, or deleted on its server: its row is off the list while Undo lasts, and
/// nothing on disk changes before ``purgeAt``.
package struct TrashedProjectRecord: Sendable, Hashable, Codable, Identifiable {
    package var id: UUID
    /// The project's row as the list had it, which Undo puts back.
    package var project: Project
    /// Where the row was in the list.
    package var index: Int
    /// When the purge runs: its workspaces go, then its folder, then what Drakkar kept of it.
    package var purgeAt: Date
    /// The machine whose folder goes: `nil` for this Mac's, else the server of a project that lives only there.
    package var machine: HostID?
    /// The row the list keeps meanwhile for a project that also has a place on a server, rooted there; `nil` when the
    /// project leaves the list.
    package var stays: Project?

    package init(
        id: UUID = UUID(),
        project: Project,
        index: Int,
        purgeAt: Date,
        machine: HostID? = nil,
        stays: Project? = nil
    ) {
        self.id = id
        self.project = project
        self.index = index
        self.purgeAt = purgeAt
        self.machine = machine
        self.stays = stays
    }
}
