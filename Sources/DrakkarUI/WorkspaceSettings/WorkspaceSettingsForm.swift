import AppKit
import DrakkarModel
import DrakkarState
import Observation

/// A line of the copy list in Workspace settings.
struct WorkspaceCopyRow: Identifiable, Hashable {
    /// What brings the line's files into a new folder.
    enum Kind: String, Hashable {
        /// A line of the copy list, copied or synced: it has a mode and ×.
        case line
        /// `.drakkar/workspace/`, which git does not see: Drakkar brings it, the line has no mode and no ×.
        case scripts
    }

    /// The line as the list keeps it; for a preset synced without a line, its path.
    var pattern: String
    /// What the line shows: a folder ends with `/`.
    var title: String
    var kind: Kind
    var mode: CopyMode = .copy
    /// The preset the line names, such as `.claude`: a tag with its agent in place of what it finds.
    var preset: SyncPreset?
    /// What the line finds: `folder`, `2 files`, `not found`; empty for a preset or a file.
    var meta = ""
    /// True when the line may be synced: one path git ignores.
    var canSync = false
    /// True for a line whose files the main checkout has and git neither tracks nor ignores.
    ///
    /// Synced, new workspaces do not get it; copied, they show it as uncommitted. The row offers Ignore
    /// (``WorkspaceSettingsMachines/ignoreTitle(for:)``).
    var isVisibleToGit = false
    /// True for a line ``isVisibleToGit`` an agent saved: it waits for the user's Allow.
    var awaitsAllow = false
    /// True for a line every machine of the project keeps the same; false for one of the machine's own.
    var isShared = false
    /// True for a line an agent asked every machine to keep the same: it stands with the shared lines and waits for
    /// the user's Allow, neither shared nor synced until then.
    var isAsked = false
    /// The files of a copied line git sees, which Ignore hides; empty for a synced line.
    var visiblePaths: [String] = []
    /// True for a line that names a folder, though its title may lack the `/`.
    var isFolder = false
    /// Steps under the line of its group whose folder holds it; 0 at the top.
    var depth = 0
    /// What the row shows under the line whose folder holds it, the rest of its path: `review.md` under `prompts/`;
    /// `nil` at the top, where the row shows ``title``.
    var shortName: String?

    var id: String { "\(kind.rawValue):\(pattern)" }

    /// What the row shows: ``shortName`` under the line that holds it, else ``title``.
    var shownName: String { shortName ?? title }

    /// True for a folder: what it names is one, or its title ends with `/`.
    var namesFolder: Bool { isFolder || title.hasSuffix("/") }

    /// Where the line keeps its place while the sheet is open: the same for both modes of a line.
    var orderKey: String { kind == .scripts ? WorkspaceSettingsForm.drakkarFolderTitle : Self.key(pattern) }

    /// The place key of `pattern`, as ``orderKey`` compares it.
    static func key(_ pattern: String) -> String { WorkspaceCopyList.normalizedPath(pattern) }
}

/// A command in the box over the commands waiting for Allow.
struct AllowCommand: Hashable {
    var command: PendingWorkspaceCommands.Command
    /// `Setup`, `Full setup` or `Teardown`.
    var label: String
    /// The command as it runs; `nil` when it clears the user's.
    var text: String?
    /// True when the text is the user's edit, which Allow saves in place of the waiting command.
    var isEdited = false
}

/// Where Workspace settings show a project's settings.
enum WorkspaceSettingsPlace: Hashable {
    /// In the project's own window.
    case project
    /// A repository of the folder of several repositories `folder`, in the folder's window: its file lies in
    /// its own folder, and its commands run in its folder of each workspace.
    case member(folder: String)
    /// The folder of several repositories itself, which is no repository: only its files for workspaces,
    /// copied or synced; its file travels with the folder.
    case folder
}

/// What the Workspace settings sheet edits: the project's setup, full setup, teardown and copy list.
///
/// Stored in This Mac: Drakkar's own settings, saved by Done. Stored in Project:
/// `.drakkar/workspace/workspace.json`, shown, not edited; only Committed / Kept local changes there. This Mac →
/// Project writes the file (``saveToRepository()``), Project → This Mac moves it back and deletes it
/// (``moveToThisMac()``). Commands an agent saved, or moved from a file nobody approved, wait for Allow
/// (``allowCommands()``) apart from the user's own; editing one makes it the user's. The copy list
/// shows what a new folder gets, each line copied or synced (``copyRows``).
@Observable
final class WorkspaceSettingsForm {
    @ObservationIgnored weak var project: ProjectStore?
    private var draft: WorkspaceSettingsDraft
    /// What the main checkout says about the lines and the presets, as last read.
    private(set) var disk: CopyListDisk
    /// Where each line stays while the sheet is open, by ``WorkspaceCopyRow/orderKey``: taken when the list
    /// is read, so a line whose mode changes keeps its place; lines added since go last.
    private var order: [String]?
    /// Counts reads of the facts: only the latest one is kept.
    @ObservationIgnored private var factsReads = 0
    /// When the copy list was last edited here or taken from a form edited later, in the order of the edits of
    /// every form, 0 for never.
    ///
    /// Of the forms of one project on several machines, the one edited last holds the list of all
    /// (``takeCopyList(from:)``).
    @ObservationIgnored private(set) var copyListEdit = 0
    /// Counts the edits of the copy list in every form.
    private static var copyListEdits = 0
    /// The read the form starts with.
    @ObservationIgnored private var initialRead: Task<Void, Never>?
    /// What `.drakkar/workspace/` holds and whether git tracks it, as last read.
    private(set) var drakkarFolder = DrakkarFolderFiles()
    private(set) var sharing: WorkspaceFileSharing = .committed
    /// The open dropdown, as `SettingsSelect` wants it.
    var isSharingMenuOpen = false
    /// The record file of the Teardown failed row whose menu is open: the row stays lit.
    var teardownMenuEntry: URL?
    let projectName: String
    let place: WorkspaceSettingsPlace
    /// The agents' files: what of them each machine keeps its own.
    @ObservationIgnored private let agents: AgentRegistry

    init(project: ProjectStore, place: WorkspaceSettingsPlace = .project) {
        self.project = project
        self.place = place
        agents = project.agents
        draft = WorkspaceSettingsDraft(project.settings.snapshot())
        disk = CopyListDisk(
            presets: project.agents.presets,
            defaultCopy: project.agents.defaultCopy,
            settingsFolders: project.agents.settingsFolders
        )
        projectName = project.project.name
        initialRead = Task { [weak self] in await self?.load() }
    }

    /// Waits for the read the form starts with, so the card first shows the list whole.
    func firstRead() async {
        await initialRead?.value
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

    var fullSetup: String {
        get { draft.fullSetup }
        set { draft.fullSetup = newValue }
    }

    /// True when the settings come from `.drakkar/workspace/workspace.json` and are read-only here.
    var isFromRepository: Bool { draft.isFromRepository }

    /// True when `.drakkar/workspace/workspace.json` took over while the user edited: the edits stay in view,
    /// read-only, until Reload or Cancel.
    var isOverridden: Bool { draft.isOverridden }

    /// True when the fields are shown, not edited.
    var isReadOnly: Bool { isFromRepository || isOverridden }

    /// True when a command or the copy list differs from what was read: closing the card unsaved loses it, also
    /// while the repository's file took over.
    var hasEdits: Bool { draft.isEdited }

    /// True when the machine's own list can be changed here.
    var canEditCopy: Bool { !isReadOnly && !snapshot.copyFromRepository }

    /// True when the lines every machine shares can be changed here: they live in Drakkar wherever the machine keeps
    /// the rest.
    var canEditShared: Bool { !isOverridden }

    /// True when `row` can be changed here: a shared line while the shared lines can, an own one while the own list
    /// can.
    func canEdit(_ row: WorkspaceCopyRow) -> Bool {
        !row.isAsked && (row.isShared ? canEditShared : canEditCopy)
    }

    /// The text of each command waiting for Allow that the user changed: the box shows it, and Allow saves
    /// it as theirs (``WorkspaceSettingsDraft/editedWaitingCommands``).
    var editedWaitingCommands: [PendingWorkspaceCommands.Command: String] { draft.editedWaitingCommands }

    /// The lines of the copy list as shown, the shared first
    /// (``copyRows(lines:removedPresets:shared:disk:carriesDrakkarFolder:order:)``).
    var copyRows: [WorkspaceCopyRow] {
        Self.copyRows(
            lines: draft.rows,
            removedPresets: draft.removedPresets,
            shared: draft.sharedList,
            disk: disk,
            carriesDrakkarFolder: carriesDrakkarFolder,
            order: order
        )
    }

    /// The lines every machine keeps the same, as shown, then those an agent asked for that wait for Allow.
    var sharedRows: [WorkspaceCopyRow] { copyRows.filter(\.isShared) + askedRows }

    /// The lines an agent asked every machine to keep the same, waiting for Allow; none once shared here.
    var askedRows: [WorkspaceCopyRow] {
        Self.askedRows(snapshot.pendingShared, disk: disk).filter { !draft.isShared($0.pattern) }
    }

    /// The lines of the machine's own list, as shown.
    var ownRows: [WorkspaceCopyRow] { copyRows.filter { !$0.isShared } }

    /// The lines of the copy list as the lists keep them, shown or not: the shared, then the own.
    var copyLines: [String] { draft.sharedRows.map(\.path) + draft.rows.map(\.path) }

    /// The presets Add file or folder suggests, as synced lines.
    var suggestions: [WorkspaceCopyRow] {
        Self.suggestions(disk: disk, list: draft.joinedList)
    }

    /// The agent's settings folder `row` of the machine's own list is, such as `.claude/`, while the shared lines can
    /// change: sharing it shares what lies in it, one by one (``AgentSettingsFolder``); `nil` for any other line.
    func settingsFolder(of row: WorkspaceCopyRow) -> AgentSettingsFolder? {
        guard !row.isShared, row.kind == .line, canEditShared else { return nil }
        return disk.settingsFolder(named: row.pattern)
    }

    /// The agent's settings folder `url`, picked in the project, is; `nil` for any other file or folder.
    func settingsFolder(at url: URL) -> AgentSettingsFolder? {
        guard let root = project?.project.root else { return nil }
        let path = WorkspaceSettingsMachines.prefix(of: url, in: root)
        return path.isEmpty ? nil : disk.settingsFolder(named: path)
    }

    /// The agents' settings folders.
    var settingsFolders: [AgentSettingsFolder] { disk.settingsFolders }

    /// Takes what the machines have as folders directly in the agents' settings folders, by line: a shared one shows
    /// with its `/` on a machine that lacks it yet.
    func takePartFolders(_ folders: Set<String>) {
        if disk.partFolders != folders { disk.partFolders = folders }
    }

    /// True when the line `path` is what an agent's settings folder may share directly in it, such as `.claude/skills`.
    func isSettingsPart(_ path: String) -> Bool {
        disk.settingsPart(named: path) != nil
    }

    /// True when every machine shares the line `path` already.
    func isSharedLine(_ path: String) -> Bool {
        draft.isShared(path)
    }

    /// True while Drakkar keeps `.drakkar/workspace/` out of git and brings it into every copy: its files are
    /// untracked and the settings are on this Mac, or in the project's file Kept local.
    var carriesDrakkarFolder: Bool {
        Self.carries(drakkarFolder, isFromRepository: isFromRepository, sharing: sharing)
    }

    /// True when `folder` has scripts git does not track and Drakkar keeps it out of git.
    static func carries(_ folder: DrakkarFolderFiles, isFromRepository: Bool, sharing: WorkspaceFileSharing) -> Bool {
        folder.isCarried(inProjectFile: isFromRepository, keptLocal: sharing == .keptLocal)
    }

    /// True once the user let the project's language servers run: the card offers Revoke.
    var languageServersAllowed: Bool { project?.languageServersAllowed ?? false }

    /// Takes back the permission of the project's language servers; they stop, and the next file asks.
    func revokeLanguageServers() {
        guard let project else { return }
        Task { await project.revokeLanguageServers() }
    }

    /// The line of the copy list for `.drakkar/workspace/`.
    static let drakkarFolderTitle = ".drakkar/workspace/"

    // MARK: - Teardown failed

    /// The deleted workspaces of the project whose teardown failed when the trash was purged, newest first:
    /// they stay in the trash until it runs.
    var failedTeardowns: [TrashedWorktree] {
        guard let project, let app = project.windowApp else { return [] }
        return app.failedTeardowns(of: project.project.root)
    }

    /// True while Run teardown again or Erase anyway works on `entry`.
    func isRunningTeardown(_ entry: TrashedWorktree) -> Bool {
        project?.windowApp?.isRunningTeardown(entry) ?? false
    }

    /// `running` while the teardown of `entry` runs again, `erasing` while Erase anyway erases it.
    func workWord(_ entry: TrashedWorktree) -> String? {
        switch project?.windowApp?.trashEntryWork[entry.recordFile] {
        case .teardown: "running"
        case .erase: "erasing"
        case nil: nil
        }
    }

    func runTeardownAgain(_ entry: TrashedWorktree) {
        guard let app = project?.windowApp else { return }
        Task { await app.runTeardownAgain(entry) }
    }

    func eraseWithoutTeardown(_ entry: TrashedWorktree) {
        guard let app = project?.windowApp else { return }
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

    private func readFailedTeardowns() async {
        await project?.windowApp?.failedTeardowns()
    }

    private func load() async {
        guard let project else { return }
        async let teardowns: Void = readFailedTeardowns()
        // On this Mac the folder is kept out of git before the card says so.
        let folder = await project.settings.keepDrakkarFolderOutOfGit()
        let facts = await readFacts()
        let sharing = isFromRepository ? await project.settings.workspaceFileSharing() : sharing
        _ = await teardowns
        // All in one turn: the card changes height once, not once per read.
        self.sharing = sharing
        drakkarFolder = folder
        order = nil
        guard let facts else { return }
        disk = facts
        order = copyRows.map(\.orderKey)
    }

    /// Reads what the lines and the presets find and whether they may be synced.
    private func refreshFacts() async {
        if let facts = await readFacts() { disk = facts }
    }

    /// Reads what the lines and the presets find and whether they may be synced.
    ///
    /// - Returns: `nil` when a later read took over.
    private func readFacts() async -> CopyListDisk? {
        guard let project else { return nil }
        factsReads += 1
        let read = factsReads
        let agents = project.agents
        let paths = copyLines
        async let readFacts = project.settings.copyListFacts(for: paths, copied: draft.joinedList.copied)
        async let readMatches = project.settings.copyMatches(paths + agents.presets.map(\.path))
        let (facts, found) = await (readFacts, readMatches)
        // Re-check after await: a later read, for lines added meanwhile, has the last word.
        guard read == factsReads else { return nil }
        return CopyListDisk(
            facts: facts,
            matches: found,
            presets: agents.presets,
            defaultCopy: agents.defaultCopy,
            settingsFolders: agents.settingsFolders,
            partFolders: disk.partFolders
        )
    }

    /// Committed or Kept local, for `.drakkar/workspace/workspace.json`; Kept local is not offered while git
    /// tracks files in `.drakkar/workspace/`.
    func setSharing(_ sharing: WorkspaceFileSharing) {
        guard sharing != .keptLocal || drakkarFolder.isTracked != true else { return }
        let previous = self.sharing
        self.sharing = sharing
        Task {
            guard let project, await project.settings.setWorkspaceFileSharing(sharing) else {
                self.sharing = previous
                return
            }
        }
    }

    /// Gives a line of the copy list the mode `mode`; synced only for a line that may be synced.
    func setMode(_ mode: CopyMode, of row: WorkspaceCopyRow) {
        guard canEdit(row) else { return }
        Self.setMode(mode, of: row, in: &draft)
        copyListEdited()
    }

    /// × of a line: a preset is remembered as removed, so it is not synced on its own; a shared one on every
    /// machine.
    func removeCopy(_ row: WorkspaceCopyRow) {
        guard canEdit(row), row.kind == .line else { return }
        draft.removeRow(row.pattern)
        copyListEdited()
        // Added back, it goes last.
        order?.removeAll { $0 == row.orderKey }
    }

    /// True when `row` can go to the other part: Share with all machines from the machine's own list, Keep on this
    /// machine only from the shared lines.
    func canMove(_ row: WorkspaceCopyRow) -> Bool {
        !row.isAsked && canEditShared && canEditCopy
    }

    /// True when `row` of the machine's own list can go to the files on every machine: it can move, and it is not
    /// what each machine keeps its own (``machineOwn(_:)``).
    func canShare(_ row: WorkspaceCopyRow) -> Bool {
        !row.isShared && canMove(row) && machineOwn(row) == nil
    }

    /// What of each machine's own `row` names, such as `.claude/settings.local.json` or an agent's whole settings
    /// folder: it never goes to the files on every machine (``AgentRegistry/machineOwn(_:)``, which the agent's
    /// tools refuse too); `nil` for any other line and `.drakkar/workspace/`.
    func machineOwn(_ row: WorkspaceCopyRow) -> MachineOwnLine? {
        row.kind == .line ? agents.machineOwn(row.pattern) : nil
    }

    /// Share with all machines: `row` of the machine's own list goes to the end of the shared lines, unless each
    /// machine keeps it its own (``canShare(_:)``); Keep on this machine only: a shared `row` goes to the end of this
    /// machine's own list, and the other machines stop copying it.
    ///
    /// Nothing is sent or overwritten: a line another machine keeps of the same name becomes this one there, and the
    /// shared line then says where it differs.
    ///
    /// - Parameters:
    ///   - row: The line, or `.drakkar/workspace/`.
    ///   - shared: True to share it, false to keep it on this machine only.
    func move(_ row: WorkspaceCopyRow, shared: Bool) {
        guard shared ? canShare(row) : row.isShared && canMove(row) else { return }
        if shared { draft.share(row.pattern) } else { draft.keepOwn(row.pattern) }
        copyListEdited()
        // It goes last in its new part.
        order?.removeAll { $0 == row.orderKey }
        Task { await refreshFacts() }
    }

    /// The names of the files inside the folder of `row` each machine keeps its own, such as `settings.local.json`.
    func ownFiles(inside row: WorkspaceCopyRow) -> [String] {
        guard let preset = row.preset else { return [] }
        return disk.defaultCopy
            .filter {
                WorkspaceCopyList.normalizedPath($0) != preset.path && WorkspaceCopyList.path($0, isIn: preset.path)
            }
            .compactMap { $0.split(separator: "/").last.map(String.init) }
    }

    /// Share of Share parts of `.claude/`: `path`, directly in an agent's settings folder, such as `.claude/skills`,
    /// goes to the end of the shared lines, synced, a line of the machine's own list of its name with it; the settings
    /// folder stays the machine's own.
    func sharePart(_ path: String) {
        guard canEditShared, !draft.isShared(path), agents.machineOwn(path) == nil else { return }
        draft.share(path)
        if !draft.isShared(path) { draft.addRow(path, mode: .sync, shared: true) }
        copyListEdited()
        order?.removeAll { $0 == WorkspaceCopyRow.key(path) }
        Task { await refreshFacts() }
    }

    private func copyListEdited() {
        Self.copyListEdits += 1
        copyListEdit = Self.copyListEdits
    }

    /// True when `other` shows the copy list of this form's project: the same project on another machine, whose
    /// list is one with this one's.
    func sharesCopyList(with other: WorkspaceSettingsForm) -> Bool {
        other !== self && other.place == place && other.projectName == projectName
    }

    /// Takes the lines every machine shares as `other` shows them when they were edited there after here: the same
    /// project on another machine, whose own list stays its own.
    func takeCopyList(from other: WorkspaceSettingsForm) {
        guard sharesCopyList(with: other), canEditShared, other.copyListEdit > copyListEdit else { return }
        copyListEdit = other.copyListEdit
        guard other.draft.sharedList != draft.sharedList else { return }
        draft.takeCopyList(of: other.draft)
        Task { await refreshFacts() }
    }

    /// The lines every machine shares, as edited here.
    var sharedList: SharedCopyList { draft.sharedList }

    /// True when the lines every machine shares were edited here.
    var isSharedListEdited: Bool { draft.isSharedListEdited }

    /// Allow of a line an agent asked every machine to keep the same: it is shared at once and starts to sync
    /// (``WorkspaceSettingsState/allowSharedLine(_:)``).
    func allowShared(_ row: WorkspaceCopyRow) {
        guard row.isAsked, canEditShared, let project else { return }
        let line = CopyRow(path: row.pattern, mode: row.mode)
        guard project.settings.allowSharedLine(line) else { return }
        // Done saves the shared lines as edited here over the ones kept: the line joins them, or Done would drop it.
        if draft.isSharedListEdited {
            draft.share(line.path)
            draft.addRow(line.path, mode: line.mode, shared: true)
            copyListEdited()
        }
        Task { await refreshFacts() }
    }

    /// × of a line an agent asked every machine to keep the same: the request goes, nothing is shared.
    func dismissShared(_ row: WorkspaceCopyRow) {
        guard row.isAsked, let project else { return }
        project.settings.dismissSharedLine(CopyRow(path: row.pattern, mode: row.mode))
    }

    /// Ignore on the machine shown: adds a synced line git sees, or the files of a copied one the row shows, to the
    /// repository's `info/exclude` there; the row turns plain once the facts are read again.
    func ignore(_ row: WorkspaceCopyRow) async {
        guard let project, row.isVisibleToGit else { return }
        switch row.mode {
        case .sync: await project.settings.ignoreOnThisMac(row.pattern)
        case .copy: await project.settings.ignoreOnThisMac(copyLine: row.pattern, paths: row.visiblePaths)
        }
        // Read even after a failure: a copied line may have hidden some of its files.
        await refreshFacts()
    }

    /// Adds a preset Add file or folder suggested as a synced line, at the end of the machine's own list; a folder
    /// of an agent's settings folder it suggests for the shared lines goes there by ``sharePart(_:)``.
    func addSuggestion(_ row: WorkspaceCopyRow) {
        guard canEditCopy else { return }
        Self.addSuggestion(row, to: &draft)
        copyListEdited()
    }

    /// Adds files or folders the user picked in the project as copied lines, of the machine's own list or of the
    /// shared ones (``addPicked(_:root:to:shared:)``).
    func addCopy(_ urls: [URL], shared: Bool = false) {
        guard shared ? canEditShared : canEditCopy, let root = project?.project.root else { return }
        let agents = agents
        Self.addPicked(urls, root: root, to: &draft, shared: shared) { agents.machineOwn($0) != nil }
        copyListEdited()
        Task { await refreshFacts() }
    }

    /// Shows the settings again after the repository's file changed on disk; edits the file takes
    /// over from stay in view until Reload (``WorkspaceSettingsDraft/diskChanged(to:)``).
    func diskChanged() {
        guard let project, draft.diskChanged(to: project.settings.snapshot()) else { return }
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
    ///   about `.drakkar/workspace/` itself; true keeps the folder out of git as settings on this Mac do.
    /// - Returns: False when the edits could not be kept: the repository's file took over, and the
    ///   card now says so.
    @discardableResult
    func save(staysOnThisMac: Bool = true) -> Bool {
        guard !isOverridden else { return false }
        guard let project else { return true }
        guard !isFromRepository else {
            // The shared lines live in Drakkar whatever keeps the machine's own settings.
            if draft.isSharedListEdited {
                project.settings.saveSharedCopyList(draft.sharedList)
                draft = WorkspaceSettingsDraft(project.settings.snapshot())
            }
            return true
        }
        guard draft.isEdited else { return true }
        guard
            project.settings.saveWorkspaceSettings(
                setup: setup,
                fullSetup: fullSetup,
                teardown: teardown,
                list: draft.list,
                shared: draft.sharedList,
                shown: draft.snapshot
            )
        else {
            // The file appeared before its change on disk reached the card.
            draft.diskChanged(to: project.settings.snapshot())
            return false
        }
        draft = WorkspaceSettingsDraft(project.settings.snapshot())
        if staysOnThisMac { Task { await project.settings.keepDrakkarFolderOutOfGit() } }
        return true
    }

    /// Stored in This Mac → Project: saves the fields, then moves them to `.drakkar/workspace/workspace.json`.
    ///
    /// - Parameter sharing: What "Move settings to the project?" chose for `.drakkar/workspace/`; `nil` when it
    ///   did not ask, and `info/exclude` stays as it is.
    func saveToRepository(sharing: WorkspaceFileSharing? = nil) {
        guard save(staysOnThisMac: false) else { return }
        Task {
            guard let project, await project.settings.saveWorkspaceFile(sharing: sharing) else { return }
            // Edits made meanwhile stay in view (``WorkspaceSettingsDraft/diskChanged(to:)``).
            draft.diskChanged(to: project.settings.snapshot())
            self.sharing = await project.settings.workspaceFileSharing()
            drakkarFolder = await project.settings.drakkarFolder()
        }
    }

    /// Stored in Project → This Mac, once the user said Move: the file's settings become Drakkar's
    /// and the file is deleted.
    func moveToThisMac() {
        Task {
            guard let project, await project.settings.moveWorkspaceSettingsToThisMac() else { return }
            draft.diskChanged(to: project.settings.snapshot())
            drakkarFolder = await project.settings.drakkarFolder()
        }
    }

    // MARK: - Texts

    /// The title of the question before Cancel, Esc or closing the window drops the card's edits.
    static let discardTitle = "Discard changes?"

    /// The line of the question before the card's edits are dropped, naming what is lost.
    ///
    /// `Your edits to Workspace settings of shop aren't saved.`
    static func discardLine(project: String) -> String {
        "Your edits to Workspace settings of \(project) aren't saved."
    }

    /// What the line under Stored in of a project on several machines begins with.
    static let machineLead = "Its own on each machine."

    /// The help under ⓘ beside Setup, a paragraph each, names of variables in backticks: the ports each workspace
    /// gets, then the variables setup, full setup and teardown get.
    ///
    /// - Parameters:
    ///   - place: Where the card shows the settings: a repository of a folder of several has its ports and its folder
    ///     in each workspace.
    ///   - name: The project's name.
    /// - Returns: The paragraphs.
    static func commandsHelp(place: WorkspaceSettingsPlace, name: String) -> [String] {
        // In a workspace of a folder each project has its own ten, by its place in the folder.
        let owner = if case .member = place { "Each project of a workspace" } else { "Each workspace" }
        let ports = "\(owner) gets 10 ports: `$PORT`, `$DRAKKAR_PORT_BASE`…`$DRAKKAR_PORT_BASE+9`."
        var variables =
            "Setup, full setup and teardown get `$DRAKKAR_WORKSPACE` (ws-4), `$DRAKKAR_WORKSPACE_INDEX` (4) and "
            + "`$DRAKKAR_WORKSPACE_KEY` (ws_4) for database names; ports come from `$DRAKKAR_PORT_BASE`."
        if case .member(let folder) = place {
            variables +=
                " In a workspace of \(folder) they run in its `\(name)/` folder; `$DRAKKAR_PROJECTS` lists the "
                + "projects in it."
        }
        return [ports, variables]
    }

    /// The name of ⓘ beside Setup: its tooltip, and the title of its help.
    static let commandsHelpTitle = "Ports and variables"
    /// The name of ⓘ beside the copy list.
    static let copyHelpTitle = "Copy and sync"

    /// A field's note as a line of its own under its name, such as `Runs when a deleted workspace is erased.`.
    static func noteSentence(_ note: String) -> String {
        guard let first = note.first else { return note }
        return first.uppercased() + note.dropFirst() + "."
    }

    /// The line under Stored in.
    ///
    /// - Parameters:
    ///   - isFromRepository: True when the settings come from `.drakkar/workspace/workspace.json`.
    ///   - sharing: Committed or Kept local, for the file.
    ///   - folder: What `.drakkar/workspace/` holds and whether git tracks it.
    ///   - name: The project's name, which a repository of a folder of several puts before its file.
    ///   - place: Where the card shows the settings.
    ///   - machine: The machine they are on, as a sentence names it (`this Mac`, `dev-1`), while the card offers
    ///     the project's machines; `nil` names none.
    /// - Returns: The line.
    static func storedInLine(
        isFromRepository: Bool,
        sharing: WorkspaceFileSharing,
        folder: DrakkarFolderFiles,
        name: String = "",
        place: WorkspaceSettingsPlace = .project,
        machine: String? = nil
    ) -> String {
        guard isFromRepository else {
            let you = machine.map { "Only you see these settings, on \($0)" } ?? "Only you see these settings"
            return folder.isTracked == true && place != .folder
                ? "\(you); the scripts in .drakkar/workspace/ are in git."
                : "\(you)."
        }
        let path = place == .project ? WorkspaceConfig.relativePath : "\(name)/\(WorkspaceConfig.relativePath)"
        let file = machine.map { "\(path) on \($0)" } ?? path
        let commit = place == .project ? "commit it to share." : "commit it in \(name)."
        switch (place, folder.isTracked, sharing) {
        case (.folder, _, _): return "In \(file) — travels with the folder, not in git."
        case (_, true?, _): return "In \(file) — \(commit)"
        case (_, _, .keptLocal): return "In \(file); all of .drakkar/workspace/ is kept out of git."
        case (_, false?, .committed) where !folder.scripts.isEmpty:
            return "In \(file) — commit it and the scripts in .drakkar/workspace/ to share."
        default: return "In \(file) — \(commit)"
        }
    }

    /// The help under ⓘ beside the copy list of the folder: what becomes of the files it does not name.
    static func folderCopyNote(_ folder: String) -> String {
        "Other files of \(folder) are linked into each workspace as they are. Copy: made once, edits stay. "
            + "Sync: edits come back on Merge."
    }

    /// The note under Committed / Kept local in the open list.
    static func sharingFootnote(_ folder: DrakkarFolderFiles) -> String {
        folder.isTracked == true
            ? WorkspaceSettingsState.trackedFolderReason
            : "Kept local keeps all of .drakkar/workspace/ out of git (.git/info/exclude)."
    }

    /// What "Move settings to the project?" says under its list for each choice.
    static func moveToProjectNote(_ sharing: WorkspaceFileSharing, scripts: Int) -> String {
        switch sharing {
        case .committed:
            scripts == 1
                ? "Git sees all of .drakkar/workspace/: commit workspace.json and the script to share them."
                : "Git sees all of .drakkar/workspace/: commit workspace.json and the \(scripts) scripts to share them."
        case .keptLocal:
            "All of .drakkar/workspace/ stays out of git, on this Mac only."
        }
    }

    /// The lines "Move settings back to this Mac?" adds about `.drakkar/workspace/` under "Setup, teardown and the
    /// copy list stay as they are.".
    static func moveBackLines(_ folder: DrakkarFolderFiles) -> [String] {
        var lines: [String] = []
        let count = folder.scripts.count
        switch folder.isTracked {
        case false? where count > 0:
            lines.append(
                count == 1
                    ? "The script in .drakkar/workspace/ stays on this Mac; Drakkar keeps it out of git again."
                    : "The \(count) scripts in .drakkar/workspace/ stay on this Mac; Drakkar keeps them out of git again."
            )
        case true? where count > 0:
            lines.append(
                count == 1
                    ? "The script in .drakkar/workspace/ is in git and stays there: Drakkar doesn’t delete it."
                    : "The \(count) scripts in .drakkar/workspace/ are in git and stay there: Drakkar doesn’t delete them."
            )
        default:
            break
        }
        if folder.isConfigTracked { lines.append("The deleted file shows in Review as a change to commit.") }
        return lines
    }

    // MARK: - Allow

    /// The commands that wait for Allow in the order of their fields, each with its label and text.
    ///
    /// The text is what Allow applies: the user's edit (``editedWaitingCommands``) in place of the waiting one;
    /// `nil` for one that clears the user's. A cleared field over a removal is no edit: it says what the box says.
    static func allowCommands(
        _ pending: WorkspaceCommandsAwaitingAllow,
        edited: [PendingWorkspaceCommands.Command: String] = [:]
    ) -> [AllowCommand] {
        let edited = edits(edited, of: pending)
        return fieldOrder.filter(pending.waiting.contains).map { command in
            let text =
                edited[command]
                ?? command.pick(
                    setup: pending.commands.setup,
                    teardown: pending.commands.teardown,
                    fullSetup: pending.commands.fullSetup
                )
            return AllowCommand(
                command: command,
                label: label(of: command),
                text: text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 },
                isEdited: edited[command] != nil
            )
        }
    }

    /// Every command of `commands`, for the box over commands whose scripts changed.
    static func allowCommands(_ commands: WorkspaceCommands) -> [AllowCommand] {
        fieldOrder.compactMap { command in
            let text = command.pick(setup: commands.setup, teardown: commands.teardown, fullSetup: commands.fullSetup)
            return text.map { AllowCommand(command: command, label: label(of: command), text: $0) }
        }
    }

    /// The head of the box over commands allowed before the scripts of `.drakkar/workspace/` changed.
    static let changedScriptsHead =
        "The scripts changed since you allowed them. The commands run only after you allow them:"

    /// The line naming the files of `.drakkar/workspace/` changed since the user allowed the commands.
    static func changedScriptsNote(_ files: [String]) -> String {
        "Changed since you approved: " + files.joined(separator: ", ")
    }

    /// The head of the box over the commands that wait for Allow: `The agent changed the setup and
    /// teardown. They run only after you allow them:`, or where they moved from; with a removal
    /// `The agent removed the full setup. This applies only after you allow it.`: what ran until now goes on
    /// running, so the old command is in its field and the box lists nothing when only removals wait.
    ///
    /// It names only the commands still as they wait, not those the user edited; with every one edited, all.
    static func allowHead(
        _ pending: WorkspaceCommandsAwaitingAllow,
        edited: [PendingWorkspaceCommands.Command: String] = [:]
    ) -> String {
        let waiting = fieldOrder.filter(pending.waiting.contains)
        let removals = pending.removals
        let edits = edits(edited, of: pending)
        let untouched = waiting.filter { edits[$0] == nil }
        let named = untouched.isEmpty ? waiting : untouched
        let what = whatWaits(
            changed: names(named.filter { !removals.contains($0) }),
            removed: names(named.filter(removals.contains)),
            by: pending.by
        )
        let cleared = edits.values.contains { WorkspaceConfig.normalizedCommand($0) == nil }
        let replaced = edits.keys.contains(where: removals.contains)
        guard cleared || !removals.isEmpty else {
            return
                "\(what) \(named.count > 1 ? "They run only after you allow them:" : "It runs only after you allow it:")"
        }
        let note = untouched.isEmpty ? editNote(clears: cleared, replaces: replaced, count: waiting.count) : nil
        let end = allowBoxCommands(pending, edited: edited).isEmpty ? "." : ":"
        return [what, note, "This applies only after you allow it\(end)"].compactMap(\.self).joined(separator: " ")
    }

    /// The rows of the box: none when only removals wait, as its head names them and their fields show what
    /// keeps running until Allow.
    static func allowBoxCommands(
        _ pending: WorkspaceCommandsAwaitingAllow,
        edited: [PendingWorkspaceCommands.Command: String] = [:]
    ) -> [AllowCommand] {
        let rows = allowCommands(pending, edited: edited)
        return rows.allSatisfy { $0.text == nil && !$0.isEdited } ? [] : rows
    }

    /// `edited` without a cleared field over a removal: the user only says what the agent said.
    private static func edits(
        _ edited: [PendingWorkspaceCommands.Command: String],
        of pending: WorkspaceCommandsAwaitingAllow
    ) -> [PendingWorkspaceCommands.Command: String] {
        edited.filter { command, text in
            !pending.removals.contains(command) || WorkspaceConfig.normalizedCommand(text) != nil
        }
    }

    /// `setup, full setup and teardown`, in the order of `commands`.
    private static func names(_ commands: [PendingWorkspaceCommands.Command]) -> String? {
        let names = commands.map { label(of: $0).lowercased() }
        guard let last = names.last else { return nil }
        return names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + last : last
    }

    /// The first sentence of the head: who changed and removed what.
    private static func whatWaits(changed: String?, removed: String?, by author: PendingWorkspaceCommands.Author)
        -> String
    {
        let file = WorkspaceConfig.relativePath
        switch (author, changed, removed) {
        case (.agent, let changed?, let removed?): return "The agent changed the \(changed) and removed the \(removed)."
        case (.agent, _, let removed?): return "The agent removed the \(removed)."
        case (.agent, let changed, nil): return "The agent changed the \(changed ?? "")."
        case (.projectFile, let changed?, let removed?):
            return "The \(changed) moved from \(file) and the \(removed) \(wasOrWere(removed)) removed from it."
        case (.projectFile, _, let removed?): return "The \(removed) \(wasOrWere(removed)) removed from \(file)."
        case (.projectFile, let changed, nil): return "The \(changed ?? "") moved from \(file)."
        }
    }

    private static func wasOrWere(_ names: String) -> String { names.contains(" and ") ? "were" : "was" }

    /// What the head says of the user's edits once every command that waits has one; `nil` for text typed over
    /// new text only, which the box shows as it is.
    private static func editNote(clears: Bool, replaces: Bool, count: Int) -> String? {
        switch (clears, replaces) {
        case (true, false): count > 1 ? "Your edits remove them." : "Your edit removes it."
        case (false, true): count > 1 ? "Your edits replace them." : "Your edit replaces it."
        case (true, true): "Your edits change them."
        case (false, false): nil
        }
    }

    /// Under a command of the box the user edited: the box shows their text, and Allow saves it.
    static let yourEditCaption = "Your edit: Allow saves it"

    /// What a command that clears the user's shows in the box.
    static let clearedCommandText = "removed"

    /// The field the box stands above: the first of the commands that wait.
    static func allowBoxField(_ pending: WorkspaceCommandsAwaitingAllow) -> PendingWorkspaceCommands.Command? {
        fieldOrder.first(where: pending.waiting.contains)
    }

    /// Setup, full setup and teardown, as the card shows them top to bottom.
    private static let fieldOrder: [PendingWorkspaceCommands.Command] = [.setup, .fullSetup, .teardown]

    private static func label(of command: PendingWorkspaceCommands.Command) -> String {
        command.pick(setup: "Setup", teardown: "Teardown", fullSetup: "Full setup")
    }

    /// Allow: applies the commands waiting for it exactly as the box shows them, the user's edits saved
    /// as theirs and the others approved.
    func allowCommands() {
        guard let pending = snapshot.pending, !isOverridden else { return }
        // A refusal means they changed since they were shown; the card reloads with the change.
        Task { await allow(commands: pending.commands, sync: []) }
    }

    /// Allow of the box over commands whose scripts changed: approves them as the box shows them.
    func allowChangedScripts() {
        guard let project, let commands = snapshot.approvable, !isOverridden else { return }
        Task { await project.settings.allowChangedScripts(shown: commands) }
    }

    /// Allow of the project's box, here or on the folder's item: its commands as the box shows them
    /// (``WorkspaceSettingsState/allowWaitingSettings(commands:edited:sync:copy:)``), the synced lines `sync` and the
    /// copied lines `copy`.
    ///
    /// The edits Allow saved are no longer edits: Done does not save them again, Cancel keeps them.
    ///
    /// - Parameters:
    ///   - commands: The waiting commands the box showed; `nil` when it showed none.
    ///   - sync: The synced lines the box showed as waiting.
    ///   - copy: The copied lines the box showed as waiting, with the files it showed.
    /// - Returns: False when the commands changed since they were shown or a line was not ignored.
    @discardableResult
    func allow(commands: WorkspaceCommands?, sync: [String], copy: [CopyLinePaths] = []) async -> Bool {
        guard let project else { return false }
        let edited = commands == nil ? [:] : editedWaitingCommands
        let allowed = await project.settings.allowWaitingSettings(
            commands: commands,
            edited: edited,
            sync: sync,
            copy: copy
        )
        // Re-read after await: only an edit still as it was sent and now saved stops being one.
        if !edited.isEmpty { draft.allowSaved(edited, fresh: project.settings.snapshot()) }
        return allowed
    }
}
