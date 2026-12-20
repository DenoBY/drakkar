import DrakkarModel
import DrakkarProtocol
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
        let backlog = BacklogStore(
            root: key,
            storage: services.backlog,
            isListed: { [weak self] path in self?.listedWorkspaces(atRoot: root).contains(path) ?? false },
            isUndoable: { [weak self] batch in self?.trash.keeps(batch) ?? false }
        )
        backlogs[key] = backlog
        backlog.startLoading()
        return backlog
    }

    /// The workspaces of the open project at `root` on any of its machines, normalized; empty for a closed project.
    ///
    /// Each holds its task: links name it by its path there.
    func listedWorkspaces(atRoot root: URL) -> [String] {
        project(at: root)?.placeGroup.flatMap { $0.workspaces.map { PathKey.normalized($0.path) } } ?? []
    }

    /// What the backlog tools of the agent of Scratch need of the project at `root` that this Mac's host does not
    /// know, `nil` for a closed one.
    func backlogToolFacts(at root: URL) -> BacklogToolFacts.OpenProject? {
        guard let project = project(at: root) else { return nil }
        let workspaces = project.workspaces.map { (PathKey.normalized($0.path), project.toolName(of: $0)) }
        return BacklogToolFacts.OpenProject(
            root: root.path(percentEncoded: false),
            workspaces: Dictionary(workspaces) { first, _ in first },
            listed: listedWorkspaces(atRoot: root),
            projectNames: project.backlogProjectNames
        )
    }

    /// Writes the backlogs waiting to be kept for the next launch, before the app quits.
    func saveBacklogs() async {
        await services.backlog?.flush()
    }
}
