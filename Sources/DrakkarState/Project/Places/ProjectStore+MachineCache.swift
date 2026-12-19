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

    /// How many Review notes Send gave the agent of `pane` wait in it for the place's server; also those the last
    /// run left, before Review takes them.
    package func waitingNoteCount(in pane: PaneModel) -> Int {
        if let review { return review.waitingNoteCount(of: pane) }
        let waiting = cachedHeldNotes?.waiting.filter { $0.pane == pane.id } ?? []
        return waiting.reduce(0) { $0 + $1.notes.count }
    }

    /// Cancel of the Review notes waiting in `pane`: they go back to Review, unsent.
    package func cancelWaitingNotes(in pane: PaneModel) {
        (review ?? app?.reviews?.store(for: self))?.cancelWaitingNotes(of: pane)
    }

    /// The place's server answers again and its place was read: the Review notes held for it go there, and the
    /// waiting ones to their agents, its Review opened for them when the last run held them; the edits of Files
    /// that waited are saved; Ask's conversations the server could not give before are read.
    func placeAnswers() async {
        if review == nil, cachedHeldNotes != nil { _ = app?.reviews?.store(for: self) }
        askStore?.placeAnswers()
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
