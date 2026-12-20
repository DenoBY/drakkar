import DrakkarModel

/// What "Move settings to the project?" shows over the card.
package struct MoveToProjectQuestion: Sendable, Hashable {
    /// The scripts in `.drakkar/workspace/` git does not track, which go to the project with the settings.
    package var scripts: [String]
    /// Committed or Kept local, as the question starts.
    package var sharing: WorkspaceFileSharing
}

extension WorkspaceSettingsMachines {
    /// This Mac → Project of the form shown: with scripts in `.drakkar/workspace/` git does not track, returns the
    /// question that names them and asks Committed or Kept local; otherwise writes the file at once.
    ///
    /// - Returns: The question; `nil` when the file was written at once, or nothing moves: the card closed while the
    ///   folder was read.
    package func moveToProject() async -> MoveToProjectQuestion? {
        let form = form
        guard let project = form.project else { return nil }
        let folder = await project.settings.drakkarFolder()
        // Re-check after await: the card may have closed meanwhile.
        guard isCounting else { return nil }
        guard folder.isUntracked, !folder.scripts.isEmpty else {
            form.saveToRepository()
            return nil
        }
        return MoveToProjectQuestion(scripts: folder.scripts, sharing: await project.settings.movingFolderSharing())
    }
}
