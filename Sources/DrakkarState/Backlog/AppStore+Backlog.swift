import DrakkarModel
import Foundation

extension AppStore {
    /// Returns the backlog of the store's root, created and read on first use; one per root.
    ///
    /// - Returns: `nil` for a hidden member of a folder of several repositories: the folder's own store
    ///   holds the one backlog of the folder.
    package func backlog(for store: ProjectStore) -> BacklogStore? {
        guard store.owner == nil else { return nil }
        return backlog(atRoot: store.project.root)
    }

    /// Returns the backlog of a project root, open or not, created and read on first use; one per root.
    func backlog(atRoot root: URL) -> BacklogStore {
        let key = PathKey.normalized(root)
        if let backlog = backlogs[key] { return backlog }
        let backlog = BacklogStore(root: key, storage: services.backlog)
        // A workspace of any of the project's machines holds its task: links name it by its path there.
        backlog.isListed = { [weak self] path in
            self?.project(at: root)?.placeGroup.contains { store in
                store.workspaces.contains { PathKey.normalized($0.path) == path }
            } ?? false
        }
        backlog.isUndoable = { [weak self] batch in self?.trash.keeps(batch) ?? false }
        backlogs[key] = backlog
        backlog.startLoading()
        return backlog
    }

    /// Writes the backlogs waiting to be kept for the next launch, before the app quits.
    func saveBacklogs() async {
        await services.backlog?.flush()
    }
}
