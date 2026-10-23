import AppKit
import DrakkarCore
import DrakkarState
import Observation

/// A line of the copy list in Workspace settings.
struct WorkspaceCopyRow: Identifiable, Hashable {
    /// What brings the line's files into a new folder.
    enum Kind: String, Hashable {
        /// The copy list: the line has ×.
        case copy
        /// An agent root git ignores: the agent files bring it, the line has no ×.
        case agentFile
        /// `.drakkar/`, which git does not see: Drakkar brings it, the line has no ×.
        case scripts
    }

    /// The pattern as the list keeps it; for an agent file, its root.
    var pattern: String
    /// What the line shows: a folder root ends with `/`.
    var title: String
    var kind: Kind

    var id: String { "\(kind.rawValue):\(pattern)" }
}

/// What the Workspace settings sheet edits: the project's setup, teardown and copy list.
///
/// Stored in This Mac: Drakkar's own settings, saved by Done. Stored in Project:
/// `.drakkar/workspace.json`, shown, not edited; only Committed / Kept local changes there. This Mac →
/// Project writes the file (``saveToRepository()``), Project → This Mac moves it back and deletes it
/// (``moveToThisMac()``). Commands an agent saved, or moved from a file nobody approved, wait for Allow
/// (``allowCommands()``) apart from the user's own; editing one makes it the user's. The copy list
/// shows what a new folder gets: the agent roots git ignores first, then `.drakkar/` while Drakkar keeps
/// it out of git and brings it itself, then the default rules that find something, then the rest.
@Observable
final class WorkspaceSettingsForm {
    @ObservationIgnored weak var project: ProjectStore?
    private var draft: WorkspaceSettingsDraft
    private(set) var matches: [String: CopyMatch] = [:]
    /// The agent roots of the project git ignores, in the agents' order.
    private(set) var agentRoots: [String] = []
    /// What `.drakkar/` holds and whether git tracks it, as last read.
    private(set) var drakkarFolder = DrakkarFolderFiles()
    private(set) var sharing: WorkspaceFileSharing = .committed
    /// The open dropdown, as `SettingsSelect` wants it.
    var isSharingMenuOpen = false
    /// The record file of the Teardown failed row whose menu is open: the row stays lit.
    var teardownMenuEntry: URL?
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

    /// The lines of the copy list: agent files first, then `.drakkar/` while Drakkar carries it, then the
    /// default rules that find something, then the rest in the list's order.
    ///
    /// A pattern that names an ignored agent root is not copied (the agent files bring it), so only
    /// the agent file's line shows it; one that names `.drakkar/` is never in the list.
    var copyRows: [WorkspaceCopyRow] {
        let ignored = Set(agentRoots)
        let agentFiles = agentRoots.map { root in
            WorkspaceCopyRow(pattern: root, title: matches[root] == .folder ? root + "/" : root, kind: .agentFile)
        }
        let scripts =
            carriesDrakkarFolder
            ? [WorkspaceCopyRow(pattern: Self.drakkarFolderTitle, title: Self.drakkarFolderTitle, kind: .scripts)]
            : []
        let copied = copy.filter {
            !Self.namesAgentFile($0, ignored: ignored) && !WorkspaceConfig.namesDrakkarFolder($0)
        }
        let defaults = copied.filter { WorkspaceConfig.defaultCopy.contains($0) && finds($0) }
        let added = copied.filter { !WorkspaceConfig.defaultCopy.contains($0) }
        return agentFiles + scripts + (defaults + added).map { WorkspaceCopyRow(pattern: $0, title: $0, kind: .copy) }
    }

    /// True while Drakkar keeps `.drakkar/` out of git and brings it into every copy: its files are
    /// untracked and the settings are on this Mac, or in the project's file Kept local.
    var carriesDrakkarFolder: Bool {
        Self.carries(drakkarFolder, isFromRepository: isFromRepository, sharing: sharing)
    }

    /// True when `folder` has scripts git does not track and Drakkar keeps it out of git.
    static func carries(_ folder: DrakkarFolderFiles, isFromRepository: Bool, sharing: WorkspaceFileSharing) -> Bool {
        folder.isCarried(inProjectFile: isFromRepository, keptLocal: sharing == .keptLocal)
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

    /// The line of the copy list for `.drakkar/`.
    static let drakkarFolderTitle = ".drakkar/"

    // MARK: - Teardown failed

    /// The deleted workspaces of the project whose teardown failed when the trash was purged, newest first:
    /// they stay in the trash until it runs.
    var failedTeardowns: [TrashedWorktree] {
        guard let project, let app = project.app else { return [] }
        return app.failedTeardowns(of: project.project.root)
    }

    /// True while Run teardown again or Erase anyway works on `entry`.
    func isRunningTeardown(_ entry: TrashedWorktree) -> Bool {
        project?.app?.isRunningTeardown(entry) ?? false
    }

    /// `running` while the teardown of `entry` runs again, `erasing` while Erase anyway erases it.
    func workWord(_ entry: TrashedWorktree) -> String? {
        switch project?.app?.trashEntryWork[entry.recordFile] {
        case .teardown: "running"
        case .erase: "erasing"
        case nil: nil
        }
    }

    func runTeardownAgain(_ entry: TrashedWorktree) {
        guard let app = project?.app else { return }
        Task { await app.runTeardownAgain(entry) }
    }

    func eraseWithoutTeardown(_ entry: TrashedWorktree) {
        guard let app = project?.app else { return }
        Task { await app.eraseWithoutTeardown(entry) }
    }

    /// `exit 1 · 2 min ago`, `exit 2 · yesterday 18:40`: how the teardown of a Teardown failed row ended,
    /// and when.
    static func failedTeardownLine(_ run: WorkspaceCommandRun, now: Date = Date(), calendar: Calendar = .current)
        -> String
    {
        let outcome =
            switch run.result {
            case .failed(let status): "exit \(status)"
            case .couldNotStart: "did not start"
            case .succeeded, .cancelled, .keptChanges, .notApproved: "did not finish"
            }
        let ended = run.started.addingTimeInterval(run.duration ?? 0)
        let seconds = now.timeIntervalSince(ended)
        let when: String
        if seconds < 60 {
            when = "just now"
        } else if seconds < 3600 {
            when = "\(Int(seconds / 60)) min ago"
        } else {
            // `Today 17:01` as Git writes it, in the middle of a line.
            let date = GitFormat.date(ended, now: now, calendar: calendar)
            when = date.prefix(1).lowercased() + date.dropFirst()
        }
        return "\(outcome) · \(when)"
    }

    private func load() async {
        guard let project else { return }
        await project.app?.failedTeardowns()
        if isFromRepository { sharing = await project.workspaceFileSharing() }
        // On this Mac the folder is kept out of git before the card says so.
        drakkarFolder = await project.keepDrakkarFolderOutOfGit()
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

    /// Committed or Kept local, for `.drakkar/workspace.json`; Kept local is not offered while git
    /// tracks files in `.drakkar/`.
    func setSharing(_ sharing: WorkspaceFileSharing) {
        guard sharing != .keptLocal || drakkarFolder.isTracked != true else { return }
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
    /// An agent file git ignores is left out: the agent files already bring it into every copy. So is
    /// `.drakkar/`, which Drakkar brings itself.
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
            guard !Self.namesAgentFile(relative, ignored: ignored), !WorkspaceConfig.namesDrakkarFolder(relative)
            else { continue }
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
    /// - Parameter staysOnThisMac: False when the settings move to the project right after, which decides
    ///   about `.drakkar/` itself; true keeps the folder out of git as settings on this Mac do.
    /// - Returns: False when the edits could not be kept: the repository's file took over, and the
    ///   card now says so.
    @discardableResult
    func save(staysOnThisMac: Bool = true) -> Bool {
        guard !isOverridden else { return false }
        guard !isFromRepository, let project else { return true }
        guard draft.isEdited else { return true }
        guard project.saveWorkspaceSettings(setup: setup, teardown: teardown, copy: copy, shown: draft.snapshot) else {
            // The file appeared before its change on disk reached the card.
            draft.diskChanged(to: project.workspaceSettings())
            return false
        }
        draft = WorkspaceSettingsDraft(project.workspaceSettings())
        if staysOnThisMac { Task { await project.keepDrakkarFolderOutOfGit() } }
        return true
    }

    /// Stored in This Mac → Project: saves the fields, then moves them to `.drakkar/workspace.json`.
    ///
    /// - Parameter sharing: What "Move settings to the project?" chose for `.drakkar/`; `nil` when it
    ///   did not ask, and `info/exclude` stays as it is.
    func saveToRepository(sharing: WorkspaceFileSharing? = nil) {
        guard save(staysOnThisMac: false) else { return }
        Task {
            guard let project, await project.saveWorkspaceFile(sharing: sharing) else { return }
            draft = WorkspaceSettingsDraft(project.workspaceSettings())
            self.sharing = await project.workspaceFileSharing()
            drakkarFolder = await project.drakkarFolder()
        }
    }

    /// Stored in Project → This Mac, once the user said Move: the file's settings become Drakkar's
    /// and the file is deleted.
    func moveToThisMac() {
        Task {
            guard let project, await project.moveWorkspaceSettingsToThisMac() else { return }
            draft = WorkspaceSettingsDraft(project.workspaceSettings())
            drakkarFolder = await project.drakkarFolder()
        }
    }

    // MARK: - Texts

    /// The line under Stored in.
    static func storedInLine(isFromRepository: Bool, sharing: WorkspaceFileSharing, folder: DrakkarFolderFiles)
        -> String
    {
        let file = WorkspaceConfig.relativePath
        guard isFromRepository else {
            return folder.isTracked == true
                ? "Only you see these settings; the scripts in .drakkar/ are in git."
                : "Only you see these settings."
        }
        switch (folder.isTracked, sharing) {
        case (true?, _): return "In \(file) — commit it to share."
        case (_, .keptLocal): return "In \(file); all of .drakkar/ is kept out of git."
        case (false?, .committed) where !folder.scripts.isEmpty:
            return "In \(file) — commit it and the scripts in .drakkar/ to share."
        default: return "In \(file) — commit it to share."
        }
    }

    /// The note under Committed / Kept local in the open list.
    static func sharingFootnote(_ folder: DrakkarFolderFiles) -> String {
        folder.isTracked == true
            ? ProjectStore.trackedFolderReason : "Kept local keeps all of .drakkar/ out of git (.git/info/exclude)."
    }

    /// What "Move settings to the project?" says under its list for each choice.
    static func moveToProjectNote(_ sharing: WorkspaceFileSharing, scripts: Int) -> String {
        switch sharing {
        case .committed:
            scripts == 1
                ? "Git sees all of .drakkar/: commit workspace.json and the script to share them."
                : "Git sees all of .drakkar/: commit workspace.json and the \(scripts) scripts to share them."
        case .keptLocal:
            "All of .drakkar/ stays out of git, on this Mac only."
        }
    }

    /// The lines "Move settings back to this Mac?" adds about `.drakkar/` under "Setup, teardown and the
    /// copy list stay as they are.".
    static func moveBackLines(_ folder: DrakkarFolderFiles) -> [String] {
        var lines: [String] = []
        let count = folder.scripts.count
        switch folder.isTracked {
        case false? where count > 0:
            lines.append(
                count == 1
                    ? "The script in .drakkar/ stays on this Mac; Drakkar keeps it out of git again."
                    : "The \(count) scripts in .drakkar/ stay on this Mac; Drakkar keeps them out of git again."
            )
        case true? where count > 0:
            lines.append(
                count == 1
                    ? "The script in .drakkar/ is in git and stays there: Drakkar doesn’t delete it."
                    : "The \(count) scripts in .drakkar/ are in git and stay there: Drakkar doesn’t delete them."
            )
        default:
            break
        }
        if folder.isConfigTracked { lines.append("The deleted file shows in Review as a change to commit.") }
        return lines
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
