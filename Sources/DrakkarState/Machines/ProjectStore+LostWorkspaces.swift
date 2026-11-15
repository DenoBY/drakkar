import DrakkarModel
import Foundation

/// A workspace of a server's place whose folder went there while its tabs are open: told once as it goes, in the
/// server category.
extension ProjectStore {
    /// The workspaces whose folders are there, before a read of the list.
    var presentWorkspaces: Set<ObjectIdentifier> {
        Set(workspaces.filter { $0.availability == .present }.map(ObjectIdentifier.init))
    }

    /// Tells of each workspace of `present` whose folder is gone on the server of this place while a tab of it is
    /// open; one Delete or Merge of this window takes, or whose tabs they retired, went on purpose.
    ///
    /// - Parameter present: ``presentWorkspaces`` before the read.
    func tellWorkspacesLost(present: Set<ObjectIdentifier>) {
        guard isServerPlace, let app, let machine = app.machines.serverName(of: place.hostId) else { return }
        for workspace in workspaces
        where workspace.availability == .missing && present.contains(ObjectIdentifier(workspace)) {
            let key = PathKey.normalized(workspace.path)
            guard !finishingByUser.contains(key), !removingWorktrees.contains(key),
                let tab = tabs(for: workspace).first(where: { $0.retirement == nil })
            else { continue }
            app.post(.workspaceLost(workspace: workspace.name, machine: machine), showing: tab, of: self)
        }
    }
}
