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
    private var draft: WorkspaceSettingsDraft
    private(set) var matches: [String: CopyMatch] = [:]
    private(set) var sharing: WorkspaceFileSharing = .committed
    /// The open dropdown, as `SettingsSelect` wants it.
    var isSharingMenuOpen = false
    let projectName: String

    init(project: ProjectStore) {
        self.project = project
        draft = WorkspaceSettingsDraft(project.workspaceSettings())
        projectName = project.project.name
        Task { [weak self] in await self?.load() }
    }

    /// The settings the card shows, as last read.
    var snapshot: WorkspaceSettingsSnapshot { draft.snapshot }

    var setup: String {
        get { draft.setup }
        set { draft.setup = newValue }
    }

    var teardown: String {
        get { draft.teardown }
        set { draft.teardown = newValue }
    }

    var copy: [String] { draft.copy }

    /// True when the settings come from `.drakkar/workspace.json` and are read-only here.
    var isFromRepository: Bool { draft.isFromRepository }

    /// True when `.drakkar/workspace.json` took over while the user edited: the edits stay in view,
    /// read-only, until Reload or Cancel.
    var isOverridden: Bool { draft.isOverridden }

    /// True when the fields are shown, not edited.
    var isReadOnly: Bool { isFromRepository || isOverridden }

    /// True when the copy list can be changed here.
    var canEditCopy: Bool { !isReadOnly && !snapshot.copyFromRepository }

    /// True once the user let the project's language servers run: the card offers Revoke.
    var languageServersAllowed: Bool { project?.languageServersAllowed ?? false }

    /// Takes back the permission of the project's language servers; they stop, and the next file asks.
    func revokeLanguageServers() {
        guard let project else { return }
        Task { await project.revokeLanguageServers() }
    }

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
        draft.copy.removeAll { $0 == pattern }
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
            if !copy.contains(relative) { draft.copy.append(relative) }
        }
        Task { await refreshMatches() }
    }

    /// Shows the settings again after the repository's file changed on disk; edits the file takes
    /// over from stay in view until Reload (``WorkspaceSettingsDraft/diskChanged(to:)``).
    func diskChanged() {
        guard let project, draft.diskChanged(to: project.workspaceSettings()) else { return }
        Task { await load() }
    }

    /// Reload: drops the edits and shows the settings of the repository's file.
    func reloadFromFile() {
        draft.reloadFromFile()
        Task { await load() }
    }

    /// Keeps Drakkar's own settings; the repository's file is never written here.
    ///
    /// - Returns: False when the edits could not be kept: the repository's file took over, and the
    ///   card now says so.
    @discardableResult
    func save() -> Bool {
        guard !isOverridden else { return false }
        guard !isFromRepository, let project else { return true }
        guard draft.isEdited else { return true }
        guard project.saveWorkspaceSettings(setup: setup, teardown: teardown, copy: copy, shown: draft.snapshot) else {
            // The file appeared before its change on disk reached the card.
            draft.diskChanged(to: project.workspaceSettings())
            return false
        }
        draft = WorkspaceSettingsDraft(project.workspaceSettings())
        return true
    }

    /// Save as .drakkar/workspace.json…: saves the fields, then moves them to the repository.
    func saveToRepository() {
        guard save() else { return }
        Task {
            guard let project, await project.saveWorkspaceFile() else { return }
            draft = WorkspaceSettingsDraft(project.workspaceSettings())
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
