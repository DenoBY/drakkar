import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

extension ReviewView: DiffDefinitionProvider {
    func diffViewCanAskDefinitions(_ diffView: DiffView) -> Bool {
        guard let heldFile, let files else { return false }
        return files.languages.canAskDefinitions(in: heldFile)
    }

    func diffViewDefinitionsWait(_ diffView: DiffView) -> String? {
        guard let heldFile, let files else { return nil }
        return files.languages.definitionsWait(in: heldFile)?.message
    }

    func diffView(_ diffView: DiffView, hasDefinitionAt position: BufferPosition) async -> Bool {
        guard let heldFile, let files else { return false }
        return await files.languages.hasDefinition(in: heldFile, at: position)
    }

    func diffView(_ diffView: DiffView, goToDefinitionAt position: BufferPosition, quietly: Bool) {
        guard let heldFile, let files else { return }
        Task { [weak self] in
            guard let target = await files.languages.definition(in: heldFile, at: position, quietly: quietly) else {
                return
            }
            // Re-check after await: Review may be gone, or show another copy or a commit.
            guard let self else { return files.languages.openDefinition(target) }
            self.goToDefinition(target, files: files)
        }
    }

    /// Shows a definition: in a file Review lists as changed, that file with the cursor on its line; in any
    /// other file, the file in Files.
    private func goToDefinition(_ target: DefinitionTarget, files: FilesStore) {
        guard showLine(target.start.line + 1, of: target.path, in: target.copy) else {
            return files.languages.openDefinition(target)
        }
    }

    /// Shows a file of `copy` Review lists as changed with the cursor on its one-based `line`, or the file alone
    /// without one: a definition, a place in code an Ask answer links.
    ///
    /// - Returns: False when Review does not show such a file of the copy, or shows a commit: nothing changes.
    func showLine(_ line: Int?, of path: String, in copy: URL) -> Bool {
        guard let target = store.target, store.shownCommit == nil,
            copy.standardizedFileURL == target.path.standardizedFileURL,
            // A file of another project than the one picked shows too: selecting it picks its project.
            store.targetFiles.contains(where: { $0.path == path && $0.kind != .deleted })
        else { return false }
        let id = line.map(DiffLineID.new)
        if shownSelection?.file.path == path, shownSelection?.commit == nil {
            // Picking the file shown again would not show it again.
            if let id { revealDefinition(id) }
            return true
        }
        closeEditor()
        pendingDefinition = id.map { (path, $0) }
        store.select(path)
        return true
    }

    /// Puts the cursor on a definition's line of the file shown, opening the fold it is in.
    func revealDefinition(_ line: DiffLineID) {
        guard diffView.reveal(line) else { return }
        diffView.placeCursor(on: line)
        if !diffView.hasKeyboard { window?.makeFirstResponder(diffView) }
    }

    /// Holds the file shown on its language server while Review shows it: the working copy's text file.
    func holdShownFile() {
        guard isShownInWindow, let selection = shownSelection, selection.commit == nil,
            selection.file.kind != .deleted, let lines = selection.newFileLines, let copy = store.target,
            let files = files ?? actions.files()
        else { return releaseHeldFile() }
        self.files = files
        let file = ReviewedFile(
            copy: copy.path,
            path: selection.file.path,
            text: lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        )
        guard file != heldFile else { return }
        heldFile = file
        Task { await files.languages.holdInReview(file) }
    }

    /// Lets go of the file shown: Review left it, or the view went.
    func releaseHeldFile() {
        guard heldFile != nil else { return }
        heldFile = nil
        guard let files else { return }
        Task { await files.languages.releaseReviewedFile() }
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
