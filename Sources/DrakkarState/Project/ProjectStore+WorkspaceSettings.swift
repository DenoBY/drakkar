import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// Where a project's setup, full setup and teardown come from.
package enum WorkspaceSettingsSource: Sendable, Hashable {
    /// `.drakkar/workspace/workspace.json`: read-only in Drakkar, its commands run only once approved.
    case repoFile
    /// Typed in Drakkar and kept in its preferences: editable, runs without asking.
    case drakkar
}

/// The workspace settings of a project, as Workspace settings and Settings show them.
package struct WorkspaceSettingsSnapshot: Sendable, Hashable {
    package var source: WorkspaceSettingsSource
    package var setup: String?
    package var teardown: String?
    /// The command that brings a workspace to the full setup when the user or the agent asks.
    package var fullSetup: String?
    /// Patterns in gitignore syntax of the untracked files copied into a new workspace: the copied lines.
    package var copy: [String]
    /// The synced lines, normalized paths in order (``WorkspaceCopyList/synced``).
    package var sync: [String] = []
    /// Presets the user removed: neither lines nor synced on their own.
    package var removedPresets: [String] = []
    /// The lines every machine of the project keeps the same, which ``copy`` and ``sync`` begin with.
    package var shared = SharedCopyList()
    /// The lines an agent asked every machine to keep the same, waiting for the user's Allow: not among ``shared``.
    package var pendingShared = SharedCopyList()
    /// The machine's own list as read; `nil` for the lines of ``copy`` and ``sync`` that are not ``shared``.
    package var ownList: WorkspaceCopyList?
    /// True when the copy list comes from the repository (`.drakkar/workspace/workspace.json` or an agent's copy-list
    /// file).
    package var copyFromRepository: Bool
    /// The agent's copy-list file the list was read from, such as `.worktreeinclude`; `nil` for a list from
    /// `.drakkar/workspace/workspace.json` or this Mac.
    package var copyListFile: String?
    /// The repository's commands as written in its file; `nil` for Drakkar's own.
    package var repositoryCommands: WorkspaceCommands?
    /// True when the commands may run without asking: the user's own, or approved exactly as they are now.
    package var isApproved: Bool
    /// True when the user answered "Run this setup?" with Skip: the commands are not run and not asked again.
    package var isSkipped: Bool
    /// The commands as the box shows them while any, saved by someone other than the user, waits for Allow;
    /// `setup`, `fullSetup` and `teardown` are what runs: a new text that waits, in place of the user's, and the
    /// user's own while a removal waits.
    package var pending: WorkspaceCommandsAwaitingAllow?
    /// The files of `.drakkar/workspace/` changed since the user allowed the commands, which then run only once allowed
    /// again; empty while a new text waits for Allow, the commands were skipped or may run.
    package var changedScripts: [String] = []
    /// The synced lines an agent saved while git saw them, in the order of ``sync``: each waits for the
    /// user's Allow while git still sees it (``CopyListFacts/awaitsAllow(_:)``).
    package var pendingSync: [String] = []
    /// The copied lines an agent saved while git saw files they name, as written, in the order of ``copy``:
    /// each waits for the user's Allow while git still sees any (``CopyListFacts/awaitsAllow(copyLine:)``).
    package var pendingCopy: [String] = []
    /// Every agent's presets of the copy list (``AgentRegistry/presets``).
    package var presets: [SyncPreset] = AgentDefinitions.known.registry.presets
    /// The agents' copy-list files read when the project has no `.drakkar/workspace/workspace.json` list
    /// (``AgentRegistry/copyListFiles``).
    package var copyListFiles: [String] = AgentDefinitions.known.registry.copyListFiles
    /// The commands with the fingerprints of `.drakkar/workspace/` that run only once approved.
    ///
    /// They are the repository's, those with a new text waiting for Allow and those the user allowed; `nil`
    /// for the user's own. A command waiting to go is among them: it still runs.
    package var approvable: WorkspaceCommands?
    /// Who wrote ``approvable``, for "Run this setup?".
    package var origin: SetupOrigin = .repository

    /// An id of the repository's commands for display; `nil` for Drakkar's own.
    package var commandHash: String? { repositoryCommands?.hash }

    /// The copy list with its modes, shared and own; its presets synced without a line are
    /// ``WorkspaceCopyList/implicitPresets``.
    package var copyList: WorkspaceCopyList {
        WorkspaceCopyList(copied: copy, synced: sync, removedPresets: removedPresets, presets: presets)
    }

    /// The machine's own list: the lines that are not ``shared``, and the presets it removed.
    package var own: WorkspaceCopyList {
        ownList ?? copyList.without(shared)
    }
}

/// A workspace waiting for the answer to "Run this setup?"; its agent starts after it.
package struct SetupWaiter: Sendable, Hashable {
    package var workspace: URL
    package var agent: AgentKind
    /// False for Run setup now in a workspace whose agent already runs: the answer starts no agent.
    package var startsAgent = true
    /// What Run runs there: the setup, or the full setup for Run full setup; never the teardown.
    package var runs: PendingWorkspaceCommands.Command = .setup
    /// True for a workspace whose machine runs the setup and starts the agent itself once the answer reaches it with
    /// the Mac's settings, as a server's agent's child: the window runs and starts nothing there.
    package var startsOnHost = false
}

/// A setup the user did not type waiting for "Run this setup?", with every workspace that waits for the answer.
///
/// One question stands for one exact set of commands: workspaces made while it is open with the
/// same commands join it, and its answer covers them all.
package struct SetupApproval: Sendable, Hashable {
    /// The first workspace that asked; the dialog names it.
    package var workspace: URL
    package var command: String
    /// The commands the question shows; Run approves exactly this text.
    package var commands: WorkspaceCommands
    package var agent: AgentKind
    /// False for Run setup now in a workspace whose agent already runs: the answer starts no agent.
    package var startsAgent = true
    /// What Run runs in ``workspace``: the setup, or the full setup for Run full setup.
    package var runs: PendingWorkspaceCommands.Command = .setup
    /// True when the machine of ``workspace`` runs the setup and starts the agent itself (``SetupWaiter/startsOnHost``).
    package var startsOnHost = false
    /// Who wrote the commands: the repository's file, an agent, the file they were moved from, or the
    /// user who allowed them on this Mac.
    package var origin: SetupOrigin = .repository
    /// Files under `.drakkar/workspace/` that differ from what the user approved last, for "Changed since you
    /// approved".
    package var changedFiles: [String] = []
    /// Workspaces that asked the same question after the first, in order.
    package var alsoWaiting: [SetupWaiter] = []

    /// Whether the question waits for the workspace at `path`, first or after.
    func asks(about path: URL) -> Bool {
        let key = PathKey.normalized(path)
        return PathKey.normalized(workspace) == key || alsoWaiting.contains { PathKey.normalized($0.workspace) == key }
    }

    /// The id the dialog answers with.
    package var hash: String { commands.hash }

    /// Every workspace the answer covers, the first one first.
    package var waiting: [SetupWaiter] {
        [
            SetupWaiter(
                workspace: workspace,
                agent: agent,
                startsAgent: startsAgent,
                runs: runs,
                startsOnHost: startsOnHost
            )
        ] + alsoWaiting
    }

    /// How many workspaces the answer covers.
    package var workspaceCount: Int { 1 + alsoWaiting.count }

    /// The question without the workspace whose normalized path is `key`: the next one waiting takes
    /// the first place; `nil` when no workspace is left to answer for.
    func without(_ key: String) -> SetupApproval? {
        var approval = self
        approval.alsoWaiting.removeAll { PathKey.normalized($0.workspace) == key }
        guard PathKey.normalized(workspace) == key else { return approval }
        guard !approval.alsoWaiting.isEmpty else { return nil }
        let next = approval.alsoWaiting.removeFirst()
        approval.workspace = next.workspace
        approval.agent = next.agent
        approval.startsAgent = next.startsAgent
        approval.runs = next.runs
        approval.startsOnHost = next.startsOnHost
        return approval
    }
}

extension ProjectStore {
    /// Reads the files of the project's workspace settings again from its machine; open Workspace settings reload
    /// when they changed.
    ///
    /// - Returns: False when the machine could not be asked: what was read before stays.
    @discardableResult
    package func reloadWorkspaceSettings() async -> Bool {
        do {
            _ = try await readWorkspaceSettingsFiles()
            return true
        } catch {
            Self.log.error("Reading the workspace settings failed", error: error)
            return false
        }
    }

    /// Reads the files of the project's workspace settings from its machine as they are now, and keeps them as
    /// ``workspaceSettingsFiles``.
    ///
    /// - Returns: The files read.
    /// - Throws: When the machine cannot be asked.
    func readWorkspaceSettingsFiles() async throws -> WorkspaceSettingsFiles {
        workspaceSettingsReads.began += 1
        let read = workspaceSettingsReads.began
        let files = try await services.workspaceSettings.files(
            of: project.root,
            copyListFiles: services.agents.copyListFiles
        )
        // Re-check after await: a read that began later may have ended first.
        guard read > workspaceSettingsReads.taken else { return files }
        workspaceSettingsReads.taken = read
        if files != workspaceSettingsFiles {
            workspaceSettingsFiles = files
            workspaceConfigRevision += 1
        }
        return files
    }

    /// Writes the project's `.drakkar/workspace/workspace.json` on its machine, then reads its settings files again.
    ///
    /// - Returns: The bytes written, `nil` when the file was deleted.
    /// - Throws: `WorkspaceFilesError`, or the machine's error.
    @discardableResult
    func writeWorkspaceConfig(_ write: WorkspaceConfigWrite) async throws -> Data? {
        let written = try await services.workspaceSettings.write(write, in: project.root)
        await reloadWorkspaceSettings()
        return written
    }

    /// The project's settings as its files, last read, and its preferences make them.
    func projectWorkspaceSettings(preferences: ProjectPreferences) -> ProjectWorkspaceSettings {
        ProjectWorkspaceSettings.read(workspaceSettingsFiles, preferences: preferences, agents: services.agents)
    }

    /// Reads the project's setup, full setup, teardown and copy list from the repository's file, else from Drakkar,
    /// as the files were last read (``reloadWorkspaceSettings()``).
    package func workspaceSettings() -> WorkspaceSettingsSnapshot {
        let preferences = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        let settings = projectWorkspaceSettings(preferences: preferences)
        let approvable = settings.commandSource.approvable
        var snapshot = WorkspaceSettingsSnapshot(
            source: .drakkar,
            setup: settings.setup,
            teardown: settings.teardown,
            fullSetup: settings.fullSetup,
            copy: settings.copy,
            sync: settings.sync,
            removedPresets: settings.removedPresets,
            copyFromRepository: settings.copyFromRepository,
            repositoryCommands: nil,
            isApproved: approvable.map(preferences.approvedCommands.contains) ?? true,
            isSkipped: approvable.map(preferences.skippedCommands.contains) ?? false,
            approvable: approvable,
            origin: settings.commandSource.origin
        )
        snapshot.presets = settings.presets
        snapshot.shared = settings.shared
        snapshot.pendingShared = settings.pendingShared
        snapshot.ownList = settings.own
        snapshot.copyListFile = settings.copyListFile
        snapshot.copyListFiles = services.agents.copyListFiles
        let marked = snapshot.copyList.rows(marked: preferences.pendingLines)
        snapshot.pendingSync = marked.filter { $0.mode == .sync }.map(\.path)
        snapshot.pendingCopy = marked.filter { $0.mode == .copy }.map(\.path)
        snapshot.pending = settings.awaiting
        if case .repository(let commands) = settings.commandSource {
            snapshot.source = .repoFile
            snapshot.repositoryCommands = commands
        }
        if let approvable, !snapshot.waitsForNewText, !snapshot.isApproved, !snapshot.isSkipped {
            snapshot.changedScripts = approvable.changedFiles(since: preferences.approvedCommands)
        }
        return snapshot
    }

    /// The files of `.drakkar/workspace/` that changed since the user last approved commands of this project.
    func changedFiles(of commands: WorkspaceCommands) -> [String] {
        let approved = app?.preferences(for: project.root).approvedCommands ?? []
        return commands.changedFiles(since: approved)
    }

    /// Done in Workspace settings: keeps the commands and the copy list in Drakkar.
    ///
    /// Each command on its own: a setup, full setup or teardown that differs from what the card showed
    /// is the user's own text, no longer waits for Allow and runs without asking. One left as shown stays
    /// what it is now, so editing only the teardown leaves a setup waiting for Allow waiting, as does
    /// a Done that only edits the copy list, a command an agent put in place of the shown one since
    /// included. A command the user allowed and left as shown keeps being checked against the scripts
    /// of `.drakkar/workspace/` (``ProjectPreferences/commandsCheckScripts``) beside the one typed. The new
    /// commands are approved when those shown are approved with the scripts as they are now; otherwise
    /// "Run this setup?" asks about them.
    ///
    /// - Parameters:
    ///   - setup: Run in each new workspace; blank clears it.
    ///   - fullSetup: Run in a workspace when the user or the agent asks; blank clears it.
    ///   - teardown: Run before a workspace is removed; blank clears it.
    ///   - list: The machine's own copy list with its modes and the presets removed (``WorkspaceSettingsDraft/list``).
    ///   - shared: The lines every machine keeps the same (``WorkspaceSettingsDraft/sharedList``); `nil` keeps them.
    ///   - shown: The settings the card read and showed the fields from.
    /// - Returns: False, nothing saved, when the repository's file supplies the commands: the card
    ///   holding the edits says so (``WorkspaceSettingsDraft/isOverridden``).
    @discardableResult
    package func saveWorkspaceSettings(
        setup: String?,
        fullSetup: String?,
        teardown: String?,
        list: WorkspaceCopyList,
        shared: SharedCopyList? = nil,
        shown: WorkspaceSettingsSnapshot
    ) -> Bool {
        saveWorkspaceSettings(
            setup: setup,
            teardown: teardown,
            fullSetup: WorkspaceConfig.normalizedCommand(fullSetup).map { .set($0) } ?? .clear,
            copy: list.copied,
            sync: list.synced,
            removedPresets: list.removedPresets,
            shared: shared,
            shown: shown
        )
    }

    /// The copy lists Done in Workspace settings keeps.
    private struct CopyListsEdit {
        var copy: [String]
        var sync: [String]?
        var removedPresets: [String]
        var shared: SharedCopyList?
    }

    /// Writes `edit` into `entry`: the shared lines, then the machine's own without them, and the marks of the lines
    /// still there in their mode.
    private static func keep(
        _ edit: CopyListsEdit,
        in entry: inout ProjectPreferences,
        current: WorkspaceSettingsSnapshot,
        agents: AgentRegistry
    ) {
        let shared = edit.shared ?? current.shared
        entry.sharedCopyList = shared.isEmpty ? nil : shared
        let list = WorkspaceCopyList(
            copied: edit.copy,
            synced: edit.sync ?? current.own.synced,
            removedPresets: edit.sync == nil ? current.own.removedPresets : edit.removedPresets,
            presets: agents.presets
        ).without(shared)
        let copy = edit.copy.filter { !shared.contains($0) }
        entry.copyPaths = copy == agents.defaultCopy ? nil : copy
        if edit.sync != nil {
            entry.syncPaths = list.synced
            entry.removedPresets = list.removedPresets
        }
        // A mark stays only on a line still there in its mode: one removed or turned to the other mode is the user's
        // own now.
        let marked = Set(current.copyList.rows(marked: entry.pendingLines))
        entry.pendingLines = shared.joined(with: list).rows.filter(marked.contains).map(\.path)
    }

    /// Done in Workspace settings whose machine's settings are in `.drakkar/workspace/workspace.json`: keeps the lines
    /// every machine shares, which live in Drakkar whatever the machine's own list does.
    ///
    /// - Parameter shared: The shared lines as edited.
    package func saveSharedCopyList(_ shared: SharedCopyList) {
        let current = workspaceSettings()
        guard shared != current.shared else { return }
        updatePreferences { entry in
            entry.sharedCopyList = shared.isEmpty ? nil : shared
            Self.dropShared(shared, fromOwnOf: &entry, defaultCopy: services.agents.defaultCopy)
        }
        workspaceConfigRevision += 1
        app?.sharedFiles.settingsChanged(of: self)
    }

    /// Allow of the line `row` an agent asked every machine to keep the same: it joins the shared lines, the machine's
    /// own line of its name goes, and the files start to sync to the other machines.
    ///
    /// - Returns: False when the line no longer waits: the user or Undo took it away meanwhile.
    @discardableResult
    package func allowSharedLine(_ row: CopyRow) -> Bool {
        guard let entry = app?.preferences(for: project.root),
            workspaceSettings().pendingShared.rows.contains(row)
        else { return false }
        let kept = entry.sharedCopyList ?? SharedCopyList()
        let shared = SharedCopyList(
            rows: kept.rows + [row],
            // A preset named again is no longer removed.
            removedPresets: kept.removedPresets.filter { $0 != WorkspaceCopyList.normalizedPath(row.path) },
            drakkarFolder: kept.drakkarFolder
        )
        updatePreferences { entry in
            entry.sharedCopyList = shared
            entry.pendingSharedList = Self.proposals(entry.pendingSharedList, without: row)
            Self.dropShared(shared, fromOwnOf: &entry, defaultCopy: services.agents.defaultCopy)
        }
        workspaceConfigRevision += 1
        app?.sharedFiles.settingsChanged(of: self)
        return true
    }

    /// × of a line an agent asked every machine to keep the same: it no longer waits, and nothing is shared.
    package func dismissSharedLine(_ row: CopyRow) {
        guard app?.preferences(for: project.root).pendingSharedList?.rows.contains(row) == true else { return }
        updatePreferences { $0.pendingSharedList = Self.proposals($0.pendingSharedList, without: row) }
        workspaceConfigRevision += 1
    }

    /// The lines an agent asked to share, `proposals`, without `row`; `nil` when none is left.
    private static func proposals(_ proposals: SharedCopyList?, without row: CopyRow) -> SharedCopyList? {
        let left = SharedCopyList(rows: (proposals?.rows ?? []).filter { $0 != row })
        return left.isEmpty ? nil : left
    }

    /// Takes the lines `shared` has out of the machine's own list kept in `entry`: a line shared while the machine
    /// kept one of its name is one line, the shared one.
    private static func dropShared(
        _ shared: SharedCopyList,
        fromOwnOf entry: inout ProjectPreferences,
        defaultCopy: [String]
    ) {
        guard !shared.isEmpty else { return }
        let copy = entry.copyPaths ?? defaultCopy
        let kept = copy.filter { !shared.contains($0) }
        if kept != copy { entry.copyPaths = kept }
        if let sync = entry.syncPaths {
            let kept = sync.filter { !shared.contains($0) }
            if kept != sync { entry.syncPaths = kept }
        }
    }

    /// Done in Workspace settings with the copy list as its lines of each mode
    /// (``saveWorkspaceSettings(setup:fullSetup:teardown:list:shown:)``).
    ///
    /// - Parameters:
    ///   - setup: Run in each new workspace; blank clears it.
    ///   - teardown: Run before a workspace is removed; blank clears it.
    ///   - fullSetup: The full setup; `.unchanged` keeps it as shown.
    ///   - copy: Patterns of the untracked files copied; the default list is kept as "not changed".
    ///   - sync: The synced lines; `nil` keeps the synced lines and removed presets as they are.
    ///   - removedPresets: The presets removed, with `sync`.
    ///   - shared: The lines every machine keeps the same; `nil` keeps them. The own list never holds one of them.
    ///   - shown: The settings the card read and showed the fields from.
    /// - Returns: False, nothing saved, when the repository's file supplies the commands.
    @discardableResult
    package func saveWorkspaceSettings(
        setup: String?,
        teardown: String?,
        fullSetup: WorkspaceConfigChange<String> = .unchanged,
        copy: [String],
        sync: [String]? = nil,
        removedPresets: [String] = [],
        shared: SharedCopyList? = nil,
        shown: WorkspaceSettingsSnapshot
    ) -> Bool {
        let current = workspaceSettings()
        guard current.source == .drakkar else { return false }
        let setup = WorkspaceConfig.normalizedCommand(setup)
        let teardown = WorkspaceConfig.normalizedCommand(teardown)
        let fullSetup: String? =
            switch fullSetup {
            case .unchanged: WorkspaceConfig.normalizedCommand(shown.fullSetup)
            case .set(let text): WorkspaceConfig.normalizedCommand(text)
            case .clear: nil
            }
        // Against what the card showed, not what is kept now: commands swapped since are not the user's.
        let typed = Set(
            PendingWorkspaceCommands.Command.allCases.filter { command in
                let shownText = command.pick(setup: shown.setup, teardown: shown.teardown, fullSetup: shown.fullSetup)
                return !Self.sameText(command.pick(setup: setup, teardown: teardown, fullSetup: fullSetup), shownText)
            }
        )
        let editedCommands = Self.allowedCommands(current, shown: shown, typed: typed).map { allowed in
            WorkspaceCommands(
                setup: typed.contains(.setup) ? setup : allowed.setup,
                teardown: typed.contains(.teardown) ? teardown : allowed.teardown,
                fullSetup: typed.contains(.fullSetup) ? fullSetup : allowed.fullSetup,
                files: allowed.files
            )
        }
        updatePreferences { entry in
            entry.workspaceSetupAnswered = true
            if !typed.isEmpty {
                // An allowed command left as it was is still checked, now beside the typed one.
                let allowedLeft = PendingWorkspaceCommands.Command.allCases.contains { command in
                    let own = command.pick(
                        setup: entry.setupCommand,
                        teardown: entry.teardownCommand,
                        fullSetup: entry.fullSetupCommand
                    )
                    return !typed.contains(command) && WorkspaceConfig.normalizedCommand(own) != nil
                }
                entry.commandsCheckScripts = entry.commandsCheckScripts && allowedLeft
                entry.pendingCommands = entry.pendingCommands?.without(typed)
            }
            if entry.commandsCheckScripts, let editedCommands, !entry.approvedCommands.contains(editedCommands) {
                entry.approvedCommands.append(editedCommands)
            }
            for command in typed {
                entry[keyPath: Self.own(command)] = command.pick(setup: setup, teardown: teardown, fullSetup: fullSetup)
            }
            let lists = CopyListsEdit(copy: copy, sync: sync, removedPresets: removedPresets, shared: shared)
            Self.keep(lists, in: &entry, current: current, agents: services.agents)
        }
        if typed.contains(.setup) { setupCommand = setup }
        workspaceConfigRevision += 1
        if (shared ?? current.shared) != current.shared { app?.sharedFiles.settingsChanged(of: self) }
        // A setup typed here is the project's setup as much as one from the file: strips offer it.
        promoteSharedDatabaseStrips()
        let waiters = takeSettledSetupQuestions()
        // Done returns at once: the setups it lets go may take long.
        if !waiters.isEmpty { Task { await startWaiters(waiters) } }
        return true
    }

    /// The commands the user allowed, when Done edits some of them and they may carry the approval over.
    ///
    /// They are approved with the scripts of `.drakkar/workspace/` as they are now, shown as they are kept now, and no
    /// new text waits for Allow, so those left are approved and the others are the user's text. One waiting
    /// to go runs until then, approved with the others.
    private static func allowedCommands(
        _ current: WorkspaceSettingsSnapshot,
        shown: WorkspaceSettingsSnapshot,
        typed: Set<PendingWorkspaceCommands.Command>
    ) -> WorkspaceCommands? {
        guard !typed.isEmpty, !current.waitsForNewText, !shown.waitsForNewText, current.isApproved,
            let allowed = current.approvable,
            sameText(current.setup, shown.setup), sameText(current.teardown, shown.teardown),
            sameText(current.fullSetup, shown.fullSetup)
        else { return nil }
        return allowed
    }

    /// Done in Workspace settings with nothing edited: the question about setting up workspaces is answered.
    package func markWorkspaceSetupAnswered() {
        guard app?.preferences(for: project.root).workspaceSetupAnswered == false else { return }
        updatePreferences { $0.workspaceSetupAnswered = true }
    }

    /// Allow in Workspace settings: applies the commands waiting for it, exactly as the card showed them.
    ///
    /// With a new text among them the commands shown, those that waited and the user's own beside them
    /// alike, are approved. With only removals nothing new is: what is left stays approved if what ran was,
    /// so a changed script does not pass under a removal. Commands kept in Drakkar become the project's
    /// setup, full setup and teardown; a new text is then checked against the scripts of `.drakkar/workspace/` it was
    /// allowed with. In `.drakkar/workspace/workspace.json` a new text is already there, and a removal leaves the file
    /// now (``allowRemovalsInFile(_:running:isApproved:approvesNewText:)``). A command of the file the box does
    /// not show, neither approved before nor the user's own, is not approved by it, and neither is a set whose
    /// scripts changed since the user last approved commands, as the box does not show that: the set then asks
    /// "Run this setup?", which shows them all with the scripts changed. Open questions then follow what Allow
    /// left (``settleSetupQuestions()``).
    ///
    /// - Parameter shown: ``WorkspaceSettingsSnapshot/pending`` as the card showed it.
    /// - Returns: False, nothing allowed, when the commands or the scripts changed since they were shown,
    ///   or, with a notice, when the file could not be written.
    @discardableResult
    package func allowWorkspaceCommands(shown: WorkspaceCommands) async -> Bool {
        // What is allowed is compared with the files as they are now, not as last read.
        guard await reloadWorkspaceSettings() else { return false }
        let settings = workspaceSettings()
        guard let pending = settings.pending, Self.normalized(pending.commands) == Self.normalized(shown) else {
            return false
        }
        let running = settings.approvable
        let keptInDrakkar = settings.source == .drakkar
        let approvesNewText =
            pending.hasNewText && (keptInDrakkar || !hasCommandUnseen(by: pending))
            && changedFiles(of: pending.commands).isEmpty
        if !keptInDrakkar, !pending.removals.isEmpty {
            guard let running else { return false }
            return await allowRemovalsInFile(
                pending,
                running: running,
                isApproved: settings.isApproved,
                approvesNewText: approvesNewText
            )
        }
        let commands = pending.commands
        let approves = approvesNewText || (running != nil && settings.isApproved)
        updatePreferences { entry in
            if keptInDrakkar {
                entry.setupCommand = commands.setup
                entry.teardownCommand = commands.teardown
                entry.fullSetupCommand = commands.fullSetup
                // With the last command gone nothing is left to check against the scripts.
                let anyLeft = [commands.setup, commands.teardown, commands.fullSetup].contains { $0 != nil }
                entry.commandsCheckScripts = pending.hasNewText || (entry.commandsCheckScripts && anyLeft)
            }
            entry.pendingCommands = nil
            guard approves else { return }
            entry.skippedCommands.removeAll { $0 == commands }
            if !entry.approvedCommands.contains(commands) { entry.approvedCommands.append(commands) }
        }
        if keptInDrakkar { setupCommand = commands.setup }
        workspaceConfigRevision += 1
        await settleSetupQuestions()
        return true
    }

    /// True when `.drakkar/workspace/workspace.json` holds a command the box over `pending` does not show that the user
    /// has not seen as such: not approved in any set and not their own text on this Mac.
    private func hasCommandUnseen(by pending: WorkspaceCommandsAwaitingAllow) -> Bool {
        let kept = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        return PendingWorkspaceCommands.Command.allCases.contains { command in
            guard !pending.waiting.contains(command),
                let text = WorkspaceConfig.normalizedCommand(Self.text(of: command, in: pending.commands))
            else { return false }
            let isOwn = WorkspaceConfig.normalizedCommand(kept[keyPath: Self.own(command)]) == text
            let wasApproved = kept.approvedCommands.contains { approved in
                WorkspaceConfig.normalizedCommand(Self.text(of: command, in: approved)) == text
            }
            return !isOwn && !wasApproved
        }
    }

    /// Allow of what waits to go from `.drakkar/workspace/workspace.json`: takes it out of the file, while the file
    /// holds what ran, and approves what is left when a new text was allowed or what ran was approved.
    ///
    /// Only the commands shown stop waiting: an agent may have saved another during the write.
    private func allowRemovalsInFile(
        _ pending: WorkspaceCommandsAwaitingAllow,
        running: WorkspaceCommands,
        isApproved: Bool,
        approvesNewText: Bool
    ) async -> Bool {
        let change = { (command: PendingWorkspaceCommands.Command) -> WorkspaceConfigChange<String> in
            pending.removals.contains(command) ? .clear : .unchanged
        }
        do {
            guard let bytes = try await readWorkspaceSettingsFiles().configToChange() else {
                workspaceConfigRevision += 1
                return false
            }
            let config = try WorkspaceConfig.decode(bytes)
            guard config.setup == running.setup, config.teardown == running.teardown,
                config.fullSetup == running.fullSetup
            else {
                // The card shows what the refused Allow did not apply.
                workspaceConfigRevision += 1
                return false
            }
            try await writeWorkspaceConfig(
                .replace(
                    WorkspaceConfigEdit(
                        setup: change(.setup),
                        teardown: change(.teardown),
                        fullSetup: change(.fullSetup)
                    ),
                    expecting: bytes
                )
            )
        } catch {
            notice = .failure(title: "Not allowed", detail: Self.fileMessage(of: error))
            workspaceConfigRevision += 1
            return false
        }
        let approves = approvesNewText || isApproved
        // The file's text as written, newline and all: what the next read compares exactly.
        let commands = pending.commands
        updatePreferences { entry in
            entry.pendingCommands = entry.pendingCommands?.without(pending.waiting)
            guard approves else { return }
            entry.skippedCommands.removeAll { $0 == commands }
            if !entry.approvedCommands.contains(commands) { entry.approvedCommands.append(commands) }
        }
        workspaceConfigRevision += 1
        await settleSetupQuestions()
        return true
    }

    /// Closes each "Run this setup?" a change of the commands left behind and starts the workspaces that waited on it.
    private func settleSetupQuestions() async {
        await startWaiters(takeSettledSetupQuestions())
    }

    /// Takes out of line every "Run this setup?" when the commands now run without asking, else those about any
    /// other set than the one that now needs approval: a question about that set stays.
    ///
    /// Nothing is approved here. The workspaces returned go through the check every start goes through, so an
    /// unapproved set asks again about what would really run, and without a command they go on as without a setup.
    ///
    /// - Returns: The workspaces that waited on the questions taken.
    private func takeSettledSetupQuestions() -> [SetupWaiter] {
        let settings = workspaceSettings()
        let settled = setupApprovals.filter { settings.runsWithoutAsking || $0.commands != settings.approvable }
        setupApprovals.removeAll(where: settled.contains)
        return settled.flatMap(\.waiting)
    }

    /// Allow in Workspace settings after the scripts of `.drakkar/workspace/` changed: approves the commands exactly
    /// as the card showed them, with the scripts as they are now.
    ///
    /// A "Run this setup?" for the same commands is answered with Run.
    ///
    /// - Parameter shown: ``WorkspaceSettingsSnapshot/approvable`` as the card showed it.
    /// - Returns: False, nothing allowed, when the commands or the scripts changed since they were shown.
    @discardableResult
    package func allowChangedScripts(shown: WorkspaceCommands) async -> Bool {
        guard await reloadWorkspaceSettings() else { return false }
        let settings = workspaceSettings()
        guard !settings.changedScripts.isEmpty, settings.approvable == shown else {
            // The card shows what the refused Allow did not approve.
            workspaceConfigRevision += 1
            return false
        }
        updatePreferences { $0.approvedCommands.append(shown) }
        workspaceConfigRevision += 1
        if let question = setupApprovals.first(where: { $0.commands == shown }) {
            await approveSetup(hash: question.hash)
        }
        return true
    }

    /// Allow in Workspace settings while the user edits commands that wait for it: applies what the box
    /// shows, the user's text where they edited a command and the waiting one elsewhere.
    ///
    /// An edited command becomes the user's own, as Done makes it, and no longer waits; the others that wait are
    /// approved as shown, together with the edited ones, as one set checked against the scripts of
    /// `.drakkar/workspace/` as they are now, unless those changed since the user last approved commands: the set then
    /// asks "Run this setup?". With no new text left unedited nothing new is approved: Allow only saves them, and takes
    /// away what waits to go; what is left stays approved if what ran was. An edit of a command that does not wait, or
    /// one that matches the shown text, as a cleared field over a removal does, is not the box's and is left to Done.
    /// Open questions then follow what Allow left (``settleSetupQuestions()``), which approves nothing: not the text
    /// the user replaced.
    ///
    /// - Parameters:
    ///   - shown: ``WorkspaceSettingsSnapshot/pending`` as the card showed it.
    ///   - edited: The text the user typed over each waiting command they changed; blank clears it.
    /// - Returns: False, nothing saved or allowed, when the commands or the scripts changed since they
    ///   were shown, or the repository's file supplies them while edits came.
    @discardableResult
    package func allowWorkspaceCommands(
        shown: WorkspaceCommands,
        edited: [PendingWorkspaceCommands.Command: String]
    ) async -> Bool {
        // What is allowed is compared with the files as they are now, not as last read.
        guard await reloadWorkspaceSettings() else { return false }
        return await allowEdited(shown: shown, edited: edited)
    }

    /// ``allowWorkspaceCommands(shown:edited:)`` once the files were read again.
    private func allowEdited(shown: WorkspaceCommands, edited: [PendingWorkspaceCommands.Command: String]) async -> Bool
    {
        let settings = workspaceSettings()
        guard let pending = settings.pending, Self.normalized(pending.commands) == Self.normalized(shown) else {
            return false
        }
        let typed = edited.filter { command, text in
            pending.waiting.contains(command) && !Self.sameText(text, Self.text(of: command, in: shown))
        }
        guard !typed.isEmpty else { return await allowWorkspaceCommands(shown: shown) }
        guard settings.source == .drakkar else { return false }
        let text = { (command: PendingWorkspaceCommands.Command) -> String? in
            guard let typedText = typed[command] else { return Self.text(of: command, in: pending.commands) }
            return WorkspaceConfig.normalizedCommand(typedText)
        }
        let commands = WorkspaceCommands(
            setup: text(.setup),
            teardown: text(.teardown),
            fullSetup: text(.fullSetup),
            files: pending.commands.files
        )
        let keepsNewText = !pending.waiting.subtracting(typed.keys).subtracting(pending.removals).isEmpty
        let approves = keepsNewText && changedFiles(of: commands).isEmpty
        // As in Done: with no new text waiting, an approval carries over to the new set.
        let carries = !pending.hasNewText && settings.approvable != nil && settings.isApproved
        updatePreferences { entry in
            for command in pending.waiting { entry[keyPath: Self.own(command)] = text(command) }
            guard keepsNewText else {
                // As Done: an allowed command left as it was is still checked, now beside the typed ones.
                let allowedLeft = PendingWorkspaceCommands.Command.allCases.contains { command in
                    typed[command] == nil && WorkspaceConfig.normalizedCommand(entry[keyPath: Self.own(command)]) != nil
                }
                entry.commandsCheckScripts = entry.commandsCheckScripts && allowedLeft
                entry.pendingCommands = entry.pendingCommands?.without(pending.waiting)
                if carries, entry.commandsCheckScripts, !entry.approvedCommands.contains(commands) {
                    entry.approvedCommands.append(commands)
                }
                return
            }
            entry.commandsCheckScripts = true
            entry.pendingCommands = nil
            guard approves else { return }
            entry.skippedCommands.removeAll { $0 == commands }
            if !entry.approvedCommands.contains(commands) { entry.approvedCommands.append(commands) }
        }
        setupCommand = commands.setup
        workspaceConfigRevision += 1
        if typed[.setup] != nil { promoteSharedDatabaseStrips() }
        await settleSetupQuestions()
        return true
    }

    /// The text of `command` among `commands`.
    private static func text(of command: PendingWorkspaceCommands.Command, in commands: WorkspaceCommands) -> String? {
        command.pick(setup: commands.setup, teardown: commands.teardown, fullSetup: commands.fullSetup)
    }

    /// Where the preferences keep the user's own `command`.
    static func own(_ command: PendingWorkspaceCommands.Command) -> WritableKeyPath<ProjectPreferences, String?> {
        command.pick(setup: \.setupCommand, teardown: \.teardownCommand, fullSetup: \.fullSetupCommand)
    }

    /// True when two commands are one once normalized: `"npm ci\n"` is `"npm ci"`.
    private static func sameText(_ one: String?, _ other: String?) -> Bool {
        WorkspaceConfig.normalizedCommand(one) == WorkspaceConfig.normalizedCommand(other)
    }

    private static func normalized(_ commands: WorkspaceCommands) -> WorkspaceCommands {
        WorkspaceCommands(
            setup: WorkspaceConfig.normalizedCommand(commands.setup),
            teardown: WorkspaceConfig.normalizedCommand(commands.teardown),
            fullSetup: WorkspaceConfig.normalizedCommand(commands.fullSetup),
            files: commands.files
        )
    }

    /// Answers "Run this setup?" with Run: approves the exact commands that question showed.
    ///
    /// The setup runs now in every workspace waiting on the question, side by side, and each one's
    /// agent starts once its setup passed; a workspace that asked with Run full setup runs its full
    /// setup instead, unless one may not run there now (``fullSetupBlock(at:)``). A workspace whose
    /// removal began or whose setup started another way while the question waited runs nothing
    /// (``markSetupRunning(at:)``). The teardown of the same file may run from now on. An answer to a
    /// question no longer pending approves nothing, nor does one about a text replaced since it was asked
    /// (``holdsTexts(of:)``).
    ///
    /// - Parameter hash: ``SetupApproval/hash`` of the question answered.
    package func approveSetup(hash: String) async {
        // Whether the question still holds is told by the files as they are now.
        await reloadWorkspaceSettings()
        guard let index = setupApprovals.firstIndex(where: { $0.hash == hash }) else { return }
        let pending = setupApprovals.remove(at: index)
        let commands = pending.commands
        if holdsTexts(of: commands) {
            updatePreferences { entry in
                entry.skippedCommands.removeAll { $0 == commands }
                if !entry.approvedCommands.contains(commands) { entry.approvedCommands.append(commands) }
            }
        }
        await startWaiters(pending.waiting)
    }

    /// True when `commands`, as a question showed them, are the texts that need approval now, whatever the scripts.
    ///
    /// Run on a replaced text must not approve it: an agent saving that text again would then pass without Allow.
    /// One about scripts that changed since does approve what it showed: the next question names what changed.
    func holdsTexts(of commands: WorkspaceCommands) -> Bool {
        guard let current = workspaceSettings().approvable else { return false }
        return current.setup == commands.setup && current.teardown == commands.teardown
            && current.fullSetup == commands.fullSetup
    }

    /// Starts what each workspace that waited on a "Run this setup?" asked for, side by side.
    private func startWaiters(_ waiters: [SetupWaiter]) async {
        await withTaskGroup(of: Void.self) { group in
            // The machine of a workspace whose agent it starts itself goes on once the Mac's settings reach it.
            for waiter in waiters where !waiter.startsOnHost {
                // Marked before the task starts: a removal or a second run may have begun while the question waited.
                let marked =
                    waiter.runs == .fullSetup
                    ? markFullSetupRunning(at: waiter.workspace) : markSetupRunning(at: waiter.workspace)
                guard marked else { continue }
                group.addTask { [self] in
                    if waiter.runs == .fullSetup {
                        await runFullSetup(in: waiter.workspace, asksApproval: true)
                    } else {
                        await runSetup(in: waiter.workspace, agent: waiter.agent, agentRuns: !waiter.startsAgent)
                    }
                }
            }
        }
    }

    /// Answers "Run this setup?" with Skip: skips the exact commands that question showed.
    ///
    /// Every workspace waiting on it starts its agent without the setup, and the teardown from the same
    /// file does not run either until the commands are approved. New workspaces skip the same commands
    /// without asking until they change; Run setup now asks again. A workspace that asked with Run full
    /// setup stays as it is; a question only such workspaces asked is not remembered as skipped. An answer
    /// to a question no longer pending skips nothing.
    ///
    /// - Parameter hash: ``SetupApproval/hash`` of the question answered.
    package func skipSetup(hash: String) {
        guard let index = setupApprovals.firstIndex(where: { $0.hash == hash }) else { return }
        let pending = setupApprovals.remove(at: index)
        let setups = pending.waiting.filter { $0.runs == .setup }
        guard !setups.isEmpty else { return }
        updatePreferences { entry in
            if !entry.skippedCommands.contains(pending.commands) { entry.skippedCommands.append(pending.commands) }
        }
        for waiter in setups {
            setSetupStatus(.skipped(SkippedSetup(command: pending.command)), at: waiter.workspace)
            if waiter.startsAgent, !waiter.startsOnHost { startAgent(in: waiter.workspace, agent: waiter.agent) }
        }
    }

    // MARK: - Branch name

    /// What is wrong with the branch a New workspace form would make, `nil` when it can be used.
    ///
    /// A blank name is fine: the branch is then `ws-N`. Taken means a local branch of that name exists.
    ///
    /// - Parameters:
    ///   - type: The branch type chosen in the form, `nil` for none.
    ///   - name: What the user typed.
    /// - Returns: The problem.
    package func branchNameProblem(type: String?, name: String?) async -> BranchNameProblem? {
        guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let branch = BranchName.compose(type: type, name: name)
        return BranchNameProblem.check(branch, existing: await takenBranches(in: project.root))
    }

    /// Local branches of the project at `root` and the branches its known copies have checked out.
    func takenBranches(in root: URL) async -> Set<String> {
        let store = projectStore(at: root)
        var taken = Set(store?.copies.compactMap(\.branch) ?? [])
        do {
            taken.formUnion(try await services.git.refs(in: root).filter { $0.kind == .local }.map(\.name))
        } catch {
            // The manager refuses an existing branch itself; the form just cannot say so early.
            Self.log.error("Branch list failed", error: error)
        }
        return taken
    }
}
