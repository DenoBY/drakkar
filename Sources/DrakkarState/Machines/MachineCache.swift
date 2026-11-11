import DrakkarModel
import Foundation

/// What this Mac last knew of a server, for while it does not answer: the places of its projects with their
/// workspaces, as the sidebar listed them.
///
/// Never taken for the truth: the server's own answer replaces it as soon as it answers.
package nonisolated struct MachineCache: Codable, Sendable, Hashable {
    package var places: [PlaceSnapshot]

    package init(places: [PlaceSnapshot] = []) {
        self.places = places
    }
}

/// A project's place on a server as its store last read it.
package nonisolated struct PlaceSnapshot: Codable, Sendable, Hashable {
    /// The place's folder there.
    package var root: String
    /// The server's home folder then, which a Location starting with `~/` names there.
    package var home: String
    /// The main checkout's branch.
    package var branch: String?
    package var additions: Int
    package var deletions: Int
    /// The workspaces, parents before their children.
    package var workspaces: [CopySnapshot]

    package init(
        root: String,
        home: String,
        branch: String?,
        additions: Int = 0,
        deletions: Int = 0,
        workspaces: [CopySnapshot] = []
    ) {
        self.root = root
        self.home = home
        self.branch = branch
        self.additions = additions
        self.deletions = deletions
        self.workspaces = workspaces
    }
}

/// A workspace of a place as its row last showed it.
package nonisolated struct CopySnapshot: Codable, Sendable, Hashable {
    package var path: String
    package var folderName: String
    package var branch: String?
    package var additions: Int
    package var deletions: Int

    package init(path: String, folderName: String, branch: String?, additions: Int, deletions: Int) {
        self.path = path
        self.folderName = folderName
        self.branch = branch
        self.additions = additions
        self.deletions = deletions
    }
}

/// Where this Mac keeps what it last knew of each server.
package nonisolated protocol MachineCacheStoring: Sendable {
    /// Returns what was kept of the server `host`; `nil` when nothing was, or it does not read.
    func load(_ host: HostID) async -> MachineCache?
    /// Keeps `cache` for the server `host` in place of what was.
    func save(_ cache: MachineCache, for host: HostID) async
}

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
