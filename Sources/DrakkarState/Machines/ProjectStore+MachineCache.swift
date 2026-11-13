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
            },
            heldNotes: review?.heldNotes ?? cachedHeldNotes,
            sessions: listedSessions
        )
    }

    /// Keeps what the Sessions list read of this place on its server, for while the server does not answer.
    func noteListedSessions(_ sessions: [SessionSummary]) {
        if listedSessions != sessions { listedSessions = sessions }
        if !sessionsListed { sessionsListed = true }
    }

    /// Hands the Review notes held for the place's server to its cache.
    func heldNotesChanged() {
        guard let (id, _) = services.server else { return }
        app?.keepCacheSoon(of: id)
    }

    /// The place's server answers again and its place was read: the Review notes held for it go there, and the
    /// queued ones to their agents, its Review opened for them when the last run held them; the edits of Files
    /// that waited are saved.
    func placeAnswers() async {
        if review == nil, cachedHeldNotes != nil { _ = app?.reviews?.store(for: self) }
        await review?.placeAnswers()
        await files?.placeAnswers()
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
        listedSessions = snapshot.sessions
    }
}
