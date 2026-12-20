import DrakkarModel
import DrakkarServices
import Foundation

extension TabPlaces {
    /// This store of a server's place as its sidebar lists it now.
    func snapshot(home: URL) -> PlaceSnapshot {
        PlaceSnapshot(
            root: root.path(percentEncoded: false),
            home: home.path(percentEncoded: false),
            branch: model.main.branch,
            additions: model.main.additions,
            deletions: model.main.deletions,
            workspaces: model.workspaces.map { copy in
                CopySnapshot(
                    path: copy.path.path(percentEncoded: false),
                    folderName: copy.folderName,
                    branch: copy.branch,
                    additions: copy.additions,
                    deletions: copy.deletions
                )
            },
            heldNotes: delegate?.review?.notebook.heldNotes ?? cachedHeldNotes,
            sessions: listedSessions
        )
    }

    /// Hands the Review notes held for the place's server to its cache.
    func heldNotesChanged() {
        guard let (id, _) = model.services.server else { return }
        app?.machinesApp.keepCacheSoon(of: id)
    }

    /// How many Review notes Send gave the agent of `pane` wait in it for the place's server; also those the last
    /// run left, before Review takes them.
    package func waitingNoteCount(in pane: PaneModel) -> Int {
        if let review = delegate?.review { return review.notebook.waitingNoteCount(of: pane) }
        let waiting = cachedHeldNotes?.waiting.filter { $0.pane == pane.id } ?? []
        return waiting.reduce(0) { $0 + $1.notes.count }
    }

    /// Cancel of the Review notes waiting in `pane`: they go back to Review, unsent.
    package func cancelWaitingNotes(in pane: PaneModel) {
        delegate?.openReview()?.notebook.cancelWaitingNotes(of: pane)
    }

    /// Lists what `snapshot` kept of the place, before its server answers.
    func showCached(_ snapshot: PlaceSnapshot) {
        model.main.branch = snapshot.branch
        model.main.additions = snapshot.additions
        model.main.deletions = snapshot.deletions
        model.workspaces = snapshot.workspaces.map { copy in
            let row = WorkspaceModel(
                path: URL(filePath: copy.path, directoryHint: .isDirectory),
                isMain: false,
                branch: copy.branch,
                folderName: copy.folderName
            )
            row.additions = copy.additions
            row.deletions = copy.deletions
            return row
        }
        model.repository = .git(hasCommits: true)
        listedSessions = snapshot.sessions
    }
}
