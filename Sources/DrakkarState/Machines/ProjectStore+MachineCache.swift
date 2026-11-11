import DrakkarModel
import DrakkarServices
import Foundation

extension ProjectStore {
    /// This store of a server's place as its sidebar lists it now.
    func snapshot(home: URL) -> PlaceSnapshot {
        PlaceSnapshot(
            root: project.root.path(percentEncoded: false),
            home: home.path(percentEncoded: false),
            branch: main.branch,
            additions: main.additions,
            deletions: main.deletions,
            workspaces: workspaces.map { copy in
                CopySnapshot(
                    path: copy.path.path(percentEncoded: false),
                    folderName: copy.folderName,
                    branch: copy.branch,
                    additions: copy.additions,
                    deletions: copy.deletions
                )
            }
        )
    }

    /// Lists what `snapshot` kept of the place, before its server answers.
    func showCached(_ snapshot: PlaceSnapshot) {
        main.branch = snapshot.branch
        main.additions = snapshot.additions
        main.deletions = snapshot.deletions
        workspaces = snapshot.workspaces.map { copy in
            let model = WorkspaceModel(
                path: URL(filePath: copy.path, directoryHint: .isDirectory),
                isMain: false,
                branch: copy.branch,
                folderName: copy.folderName
            )
            model.additions = copy.additions
            model.deletions = copy.deletions
            return model
        }
        repository = .git(hasCommits: true)
    }
}
