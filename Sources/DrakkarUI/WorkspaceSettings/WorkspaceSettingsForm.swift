import AppKit
import DrakkarCore
import DrakkarState
import Observation

/// A line of the copy list in Workspace settings.
struct WorkspaceCopyRow: Identifiable, Hashable {
    /// The pattern as the list keeps it; for an agent file, its root.
    var pattern: String
    /// What the line shows: a folder root ends with `/`.
    var title: String
    /// An agent root git ignores: the agent files bring it, the line has no ×.
    var isAgentFile: Bool

    var id: String { (isAgentFile ? "agent:" : "copy:") + pattern }
}

/// What the Workspace settings sheet edits: the project's setup, teardown and copy list
/// (`WorkspaceSettings.dc.html`).
///
/// Stored in This Mac: Drakkar's own settings, saved by Done. Stored in Project:
/// `.drakkar/workspace.json`, shown, not edited; only Committed / Kept local changes there. This Mac →
/// Project writes the file (``saveToRepository()``), Project → This Mac moves it back and deletes it
/// (``moveToThisMac()``). Commands an agent saved, or moved from a file nobody approved, wait for Allow
/// (``allowCommands()``) apart from the user's own; editing one makes it the user's. The copy list
/// shows what a new folder gets: the agent roots git ignores first, then the default rules that find
/// something, then the rest.
@Observable
final class WorkspaceSettingsForm {
    @ObservationIgnored weak var project: ProjectStore?
    private var draft: WorkspaceSettingsDraft
    private(set) var matches: [String: CopyMatch] = [:]
    /// The agent roots of the project git ignores, in the agents' order.
    private(set) var agentRoots: [String] = []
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

    /// True while setup or teardown is edited: Done makes the edited one the user's own, and Allow waits.
    var areCommandsEdited: Bool { draft.areCommandsEdited }

    /// The lines of the copy list: agent files first, then the default rules that find something,
    /// then the rest in the list's order.
    ///
    /// A pattern that names an ignored agent root is not copied (the agent files bring it), so only
    /// the agent file's line shows it.
    var copyRows: [WorkspaceCopyRow] {
        let ignored = Set(agentRoots)
        let agentFiles = agentRoots.map { root in
            WorkspaceCopyRow(pattern: root, title: matches[root] == .folder ? root + "/" : root, isAgentFile: true)
        }
        let copied = copy.filter { !Self.namesAgentFile($0, ignored: ignored) }
        let defaults = copied.filter { WorkspaceConfig.defaultCopy.contains($0) && finds($0) }
        let added = copied.filter { !WorkspaceConfig.defaultCopy.contains($0) }
        return agentFiles + (defaults + added).map { WorkspaceCopyRow(pattern: $0, title: $0, isAgentFile: false) }
    }

    private func finds(_ pattern: String) -> Bool {
        switch matches[pattern] {
        case .files, .file, .folder, .unknown: true
        case .notFound, nil: false
        }
    }

    private static func namesAgentFile(_ pattern: String, ignored: Set<String>) -> Bool {
        AgentFileSet.all.contains { files in files.agentRoot(ofPattern: pattern).map(ignored.contains) == true }
    }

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
        agentRoots = await project.ignoredAgentRoots()
        await refreshMatches()
    }

    private func refreshMatches() async {
        guard let project else { return }
        let patterns = copy
        let roots = agentRoots
        let found = await project.copyMatches(patterns + roots)
        // Re-check after await: the list may have changed while the folder was read.
        guard patterns == copy, roots == agentRoots else { return }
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
    ///
    /// An agent file git ignores is left out: the agent files already bring it into every copy.
    func addCopy(_ urls: [URL]) {
        guard let root = project?.project.root else { return }
        let base = root.standardizedFileURL.path(percentEncoded: false)
        let ignored = Set(agentRoots)
        for url in urls {
            let path = url.standardizedFileURL.path(percentEncoded: false)
            guard path.hasPrefix(base) else { continue }
            var relative = String(path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !relative.isEmpty else { continue }
            if url.hasDirectoryPath { relative += "/" }
            guard !Self.namesAgentFile(relative, ignored: ignored) else { continue }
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

    /// Stored in This Mac → Project: saves the fields, then moves them to `.drakkar/workspace.json`.
    func saveToRepository() {
        guard save() else { return }
        Task {
            guard let project, await project.saveWorkspaceFile() else { return }
            draft = WorkspaceSettingsDraft(project.workspaceSettings())
            sharing = await project.workspaceFileSharing()
        }
    }

    /// Stored in Project → This Mac, once the user said Move: the file's settings become Drakkar's
    /// and the file is deleted.
    func moveToThisMac() {
        Task {
            guard let project, await project.moveWorkspaceSettingsToThisMac() else { return }
            draft = WorkspaceSettingsDraft(project.workspaceSettings())
        }
    }

    /// Allow: approves the setup and teardown waiting for it, exactly as the card shows them.
    func allowCommands() {
        guard let project, let pending = snapshot.pending, !isOverridden, !areCommandsEdited else { return }
        // A refusal means they changed since they were shown; the card reloads with the change.
        Task { await project.allowWorkspaceCommands(shown: pending.commands) }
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
