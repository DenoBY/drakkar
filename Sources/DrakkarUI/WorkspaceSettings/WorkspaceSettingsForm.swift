import AppKit
import DrakkarCore
import DrakkarState
import Observation

/// What the Workspace settings window edits: the project's setup, teardown and copy list.
///
/// Settings from `.drakkar/workspace.json` are shown, not edited; only Committed / Kept local
/// changes there. Drakkar's own settings are saved when the window closes.
@Observable
final class WorkspaceSettingsForm {
    @ObservationIgnored weak var project: ProjectStore?
    private(set) var snapshot: WorkspaceSettingsSnapshot
    var setup: String
    var teardown: String
    private(set) var copy: [String]
    private(set) var matches: [String: CopyMatch] = [:]
    private(set) var sharing: WorkspaceFileSharing = .committed
    /// The open dropdown, as `SettingsSelect` wants it.
    var isSharingMenuOpen = false
    let projectName: String

    init(project: ProjectStore) {
        self.project = project
        let snapshot = project.workspaceSettings()
        self.snapshot = snapshot
        setup = snapshot.setup ?? ""
        teardown = snapshot.teardown ?? ""
        copy = snapshot.copy
        projectName = project.project.name
        Task { [weak self] in await self?.load() }
    }

    /// True when the settings come from `.drakkar/workspace.json` and are read-only here.
    var isFromRepository: Bool { snapshot.source == .repoFile }

    /// True when the copy list can be changed here.
    var canEditCopy: Bool { !isFromRepository && !snapshot.copyFromRepository }

    private func load() async {
        guard let project else { return }
        if isFromRepository { sharing = await project.workspaceFileSharing() }
        await refreshMatches()
    }

    private func refreshMatches() async {
        guard let project else { return }
        let patterns = copy
        let found = await project.copyMatches(patterns)
        // Re-check after await: the list may have changed while the folder was read.
        guard patterns == copy else { return }
        matches = found
    }

    /// Committed or Kept local, for `.drakkar/workspace.json`.
    func setSharing(_ sharing: WorkspaceFileSharing) {
        let previous = self.sharing
        self.sharing = sharing
        Task {
            guard let project, await project.setWorkspaceFileSharing(sharing) else {
                self.sharing = previous
                return
            }
        }
    }

    func removeCopy(_ pattern: String) {
        copy.removeAll { $0 == pattern }
    }

    /// Adds files or folders the user picked in the project; a folder is written `name/`.
    func addCopy(_ urls: [URL]) {
        guard let root = project?.project.root else { return }
        let base = root.standardizedFileURL.path(percentEncoded: false)
        for url in urls {
            let path = url.standardizedFileURL.path(percentEncoded: false)
            guard path.hasPrefix(base) else { continue }
            var relative = String(path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !relative.isEmpty else { continue }
            if url.hasDirectoryPath { relative += "/" }
            if !copy.contains(relative) { copy.append(relative) }
        }
        Task { await refreshMatches() }
    }

    /// Shows the settings again after the repository's file changed on disk.
    ///
    /// A field the user changed keeps what they typed while it can still be saved here; the others show
    /// the new settings. Edits the repository's file takes over from are reported, not dropped unseen.
    func reload() {
        guard let project else { return }
        let fresh = project.workspaceSettings()
        guard fresh != snapshot else { return }
        let old = snapshot
        let edited = isEdited
        snapshot = fresh
        if edited, isFromRepository, old.source == .drakkar {
            // The store refuses them now and says so.
            project.saveWorkspaceSettings(setup: setup, teardown: teardown, copy: copy)
        }
        if isFromRepository || setup == (old.setup ?? "") { setup = fresh.setup ?? "" }
        if isFromRepository || teardown == (old.teardown ?? "") { teardown = fresh.teardown ?? "" }
        if !canEditCopy || copy == old.copy { copy = fresh.copy }
        Task { await load() }
    }

    /// True when a field differs from the settings last read.
    private var isEdited: Bool {
        setup != (snapshot.setup ?? "") || teardown != (snapshot.teardown ?? "") || copy != snapshot.copy
    }

    /// Keeps Drakkar's own settings; the repository's file is never written here.
    ///
    /// - Returns: False when the edits could not be kept: the repository's file took over meanwhile.
    @discardableResult
    func save() -> Bool {
        guard !isFromRepository, let project else { return true }
        guard isEdited else { return true }
        guard project.saveWorkspaceSettings(setup: setup, teardown: teardown, copy: copy) else { return false }
        snapshot = project.workspaceSettings()
        return true
    }

    /// Save as .drakkar/workspace.json…: saves the fields, then moves them to the repository.
    func saveToRepository() {
        guard save() else { return }
        Task {
            guard let project, await project.saveWorkspaceFile() else { return }
            snapshot = project.workspaceSettings()
            sharing = await project.workspaceFileSharing()
        }
    }

    /// What the copy list shows after a pattern: `2 files`, `not found`, `folder · cloned`.
    func matchText(_ pattern: String) -> String {
        switch matches[pattern] {
        case .files(let count): count == 1 ? "1 file" : "\(count) files"
        case .folder: "folder · cloned"
        case .notFound: "not found"
        case .file, .unknown, nil: ""
        }
    }
}
