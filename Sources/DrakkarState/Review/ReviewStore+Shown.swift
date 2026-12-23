import DrakkarModel

/// What the Changes panel shows, read from its ``ReviewStore/changes``.
extension ReviewStore {
    /// The working copy the panel shows.
    package var target: WorkspaceModel? { changes?.copy }
    /// The commit the panel shows in place of the target's changes, `nil` for the changes.
    package var shownCommit: Commit? { changes?.commit }
    var notesPlace: ReviewNotesPlace? { changes?.notesPlace }
    /// The changed files listed: the target's, or those of the project picked among several.
    package var files: [ReviewFile] { changes?.files ?? [] }
    package var isLoading: Bool { changes?.isLoading ?? false }
    package var loadError: String? { changes?.loadError }
    package var agentFiles: ReviewAgentFiles { changes?.agentFiles ?? ReviewAgentFiles() }
    package var projects: [ReviewProjectSlice] { changes?.projects ?? [] }
    package var targetProjects: [CopyProject] { changes?.places ?? [] }
    package var showsProjects: Bool { changes?.showsProjects ?? false }
    package var shownProject: String? { changes?.shownProject }
    package var targetFacts: CopyFacts? { changes?.facts }
    package var targetMergeRefusal: MergeRefusal? { changes?.mergeRefusal }
    package var comparison: ReviewComparison { changes?.comparison ?? .uncommitted }
    package var compareBase: String? { changes?.compareBase }
    package var foundBase: ReviewBase? { changes?.foundBase }
    package var commitsAhead: Int { changes?.commitsAhead ?? 0 }
    package func slice(of prefix: String) -> ReviewProjectSlice? { changes?.slice(of: prefix) }
}
