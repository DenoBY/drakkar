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
    func reload() {
        guard let project else { return }
        let fresh = project.workspaceSettings()
        guard fresh != snapshot else { return }
        snapshot = fresh
        setup = fresh.setup ?? ""
        teardown = fresh.teardown ?? ""
        copy = fresh.copy
        Task { await load() }
    }

    /// Keeps Drakkar's own settings; the repository's file is never written here.
    func save() {
        guard !isFromRepository, let project else { return }
        let changed =
            setup != (snapshot.setup ?? "") || teardown != (snapshot.teardown ?? "") || copy != snapshot.copy
        guard changed else { return }
        project.saveWorkspaceSettings(setup: setup, teardown: teardown, copy: copy)
        snapshot = project.workspaceSettings()
    }

    /// Save as .drakkar/workspace.json…: saves the fields, then moves them to the repository.
    func saveToRepository() {
        save()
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
