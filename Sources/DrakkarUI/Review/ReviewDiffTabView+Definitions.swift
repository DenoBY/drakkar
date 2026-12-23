import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

extension ReviewDiffTabView: DiffDefinitionProvider {
    func diffViewCanAskDefinitions(_ diffView: DiffView) -> Bool {
        guard let heldFile, let files else { return false }
        return files.languages.canAskDefinitions(in: heldFile)
    }

    func diffViewDefinitionRefusal(_ diffView: DiffView) -> DefinitionRefusal? {
        guard let heldFile, let files else { return nil }
        return files.languages.definitionRefusal(in: heldFile)
    }

    func diffView(_ diffView: DiffView, hasDefinitionAt position: BufferPosition) async -> Bool {
        guard let heldFile, let files else { return false }
        return await files.languages.hasDefinition(in: heldFile, at: position)
    }

    func diffView(_ diffView: DiffView, goToDefinitionAt position: BufferPosition, quietly: Bool) {
        guard let heldFile, let files else { return }
        let asked = heldFile
        Task { [weak self] in
            let target = await files.languages.definition(in: asked, at: position, quietly: quietly)
            // Re-check after await: the tab may be gone, behind another one, or show another file.
            guard let target, let self, self.heldFile?.isSameFile(as: asked) == true else { return }
            self.goToDefinition(target, files: files)
        }
    }

    /// Shows a definition: in a file changed in the same copy, its diff with the cursor on its line; in any other
    /// file, the file in a tab beside this one.
    private func goToDefinition(_ target: DefinitionTarget, files: FilesStore) {
        guard showLine(target.start.line + 1, of: target.path, in: target.copy) else {
            return files.languages.openDefinition(target)
        }
    }

    /// Shows the diff of a changed file of `copy` with the cursor on its one-based `line`, or the diff alone without
    /// one: a definition, a place in code an Ask answer links.
    ///
    /// - Returns: False when the file is not one of the changes shown, or they are a commit's: nothing changes.
    func showLine(_ line: Int?, of path: String, in copy: URL) -> Bool {
        guard let changes, changes.copy.path.standardizedFileURL == copy.standardizedFileURL,
            changes.showsForDefinition(path)
        else { return false }
        let id = line.map(DiffLineID.new)
        if shownSelection?.file.path == path, shownSelection?.commit == nil {
            if let id { revealDefinition(id) }
            return true
        }
        closeEditor()
        screen.pendingDefinition = id.map { (path, $0) }
        screen.store.open(path, of: changes)
        return true
    }

    /// Puts the cursor on the definition its tab came forward for; the wait ends with whatever file it shows.
    func revealPendingDefinition() {
        guard isShownInWindow, let pending = screen.pendingDefinition, let selection = shownSelection else { return }
        screen.pendingDefinition = nil
        if selection.file.path == pending.path, selection.commit == nil { revealDefinition(pending.line) }
    }

    /// Puts the cursor on a definition's line of the file shown, opening the fold it is in.
    func revealDefinition(_ line: DiffLineID) {
        guard diffView.reveal(line) else { return }
        diffView.placeCursor(on: line)
        if !diffView.hasKeyboard { window?.makeFirstResponder(diffView) }
    }

    /// Holds the file shown on its language server while its tab is in front: the working copy's text file.
    func holdShownFile() {
        guard isShownInWindow, let selection = shownSelection, selection.commit == nil,
            selection.file.kind != .deleted, let lines = selection.newFileLines, let copy = changes?.copy,
            let files = files ?? screen.actions.files()
        else { return releaseHeldFile() }
        self.files = files
        let file = ReviewedFile(
            copy: copy.path,
            path: selection.file.path,
            text: lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        )
        guard file != heldFile else { return }
        heldFile = file
        // The server of the tab in front before may wait for the same Start: its state does not change, and nothing
        // renders the question here.
        if let project = screen.project { showPermissionQuestion(project) }
        Task { await files.languages.holdInReview(file) }
    }

    /// Lets go of the file shown: its tab left the front, or closed.
    func releaseHeldFile() {
        guard let held = heldFile else { return }
        heldFile = nil
        guard let files else { return }
        Task { await files.languages.releaseReviewedFile(held) }
    }

    /// The question over the diff while the shown file's server waits for the project's Start, as in Files.
    func showPermissionQuestion(_ project: ProjectStore) {
        // Read whether a file is held or not: the file is held outside the render too (the view shown again),
        // and the render has to follow the server's state and the project's answer then.
        let waits = files?.languages.reviewAsksToStartServers == true
        let asks = waits && heldFile != nil
        if asks, permissionBar.isHidden { permissionBar.show(project: project.project.name) }
        guard permissionBar.isHidden == asks else { return }
        permissionBar.isHidden = !asks
        needsLayout = true
    }
}
