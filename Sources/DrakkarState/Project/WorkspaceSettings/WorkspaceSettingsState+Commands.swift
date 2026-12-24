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
    /// The commands the user did not type while any waits for Allow: `setup`, `fullSetup` and `teardown` hold them.
    package var pending: WorkspaceCommandsAwaitingAllow?
    /// An agent's request about the commands, as the box shows it; `setup`, `fullSetup` and `teardown` work until its
    /// Allow.
    package var asked: AskedWorkspaceCommands?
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
    /// They are the repository's, those kept in Drakkar that wait for Allow and those the user allowed; `nil`
    /// for the user's own.
    package var approvable: WorkspaceCommands?
    /// Who wrote ``approvable``, for "Run this setup?".
    package var origin: SetupOrigin = .repository

    package func start(_ command: PendingWorkspaceCommands.Command) -> WorkspaceCommandStart? {
        let text = command.pick(setup: setup, teardown: teardown, fullSetup: fullSetup)
        guard let text else { return asked?.start(command) }
        return WorkspaceCommandStart(text: text, approvable: approvable, origin: origin)
    }

    var askedInQuestions: [WorkspaceCommands] {
        let added = [PendingWorkspaceCommands.Command.setup, .fullSetup].compactMap { asked?.start($0)?.approvable }
        return (runsWithoutAsking ? [] : [approvable].compactMap(\.self)) + added
    }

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

extension WorkspaceSettingsState {
    /// Done in Workspace settings: keeps the commands and the copy list in Drakkar.
    ///
    /// Each command on its own: a setup, full setup or teardown that differs from what the card showed
    /// is the user's own text, no longer waits for Allow and runs without asking. One left as shown stays
    /// what it is now, so editing only the teardown leaves a setup waiting for Allow waiting, as does
    /// a Done that only edits the copy list. An agent's request keeps waiting, but for a command that now has the text
    /// it asked for. A command the user allowed and left as shown keeps being checked against the scripts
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
        let current = snapshot()
        guard shared != current.shared else { return }
        updatePreferences { entry in
            entry.sharedCopyList = shared.isEmpty ? nil : shared
            Self.dropShared(shared, fromOwnOf: &entry, defaultCopy: services.agents.defaultCopy)
        }
        revision += 1
        delegate?.sharedCopyListChanged()
    }

    /// Allow of the line `row` an agent asked every machine to keep the same: it joins the shared lines, the machine's
    /// own line of its name goes, and the files start to sync to the other machines.
    ///
    /// - Returns: False when the line no longer waits: the user or Undo took it away meanwhile.
    @discardableResult
    package func allowSharedLine(_ row: CopyRow) -> Bool {
        guard let entry = app?.preferencesApp.preferences(for: root),
            snapshot().pendingShared.rows.contains(row)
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
        revision += 1
        delegate?.sharedCopyListChanged()
        return true
    }

    /// × of a line an agent asked every machine to keep the same: it no longer waits, and nothing is shared.
    package func dismissSharedLine(_ row: CopyRow) {
        guard app?.preferencesApp.preferences(for: root).pendingSharedList?.rows.contains(row) == true else { return }
        updatePreferences { $0.pendingSharedList = Self.proposals($0.pendingSharedList, without: row) }
        revision += 1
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
        let current = snapshot()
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
                let texts = WorkspaceCommands(setup: setup, teardown: teardown, fullSetup: fullSetup)
                entry.dropRequested(typed, in: texts)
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
        revision += 1
        if (shared ?? current.shared) != current.shared { delegate?.sharedCopyListChanged() }
        // A setup typed here is the project's setup as much as one from the file: strips offer it.
        delegate?.promoteSharedDatabaseStrips()
        delegate?.settleSetupQuestionsSoon()
        return true
    }

    /// The commands the user allowed, when Done edits some of them and they may carry the approval over.
    ///
    /// They are approved with the scripts of `.drakkar/workspace/` as they are now, shown as they are kept now, and
    /// none waits for Allow, so those left are approved and the others are the user's text.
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
        guard app?.preferencesApp.preferences(for: root).workspaceSetupAnswered == false else { return }
        updatePreferences { $0.workspaceSetupAnswered = true }
    }

    /// Allow in Workspace settings: applies the commands the user did not type that wait for it, exactly as the card
    /// showed them.
    ///
    /// The commands shown, those that waited and the user's own beside them alike, are approved. Commands kept in
    /// Drakkar become the project's setup, full setup and teardown, checked against the scripts of
    /// `.drakkar/workspace/` they were allowed with; those of `.drakkar/workspace/workspace.json` are there already. A
    /// command of the file the box does not show, neither approved before nor the user's own, is not approved by it,
    /// and neither is a set whose scripts changed since the user last approved commands, as the box does not show that:
    /// the set then asks "Run this setup?", which shows them all with the scripts changed. Open questions then follow
    /// what Allow left (``WorkspaceSetups/settleSetupQuestions()``).
    ///
    /// - Parameter shown: ``WorkspaceSettingsSnapshot/pending`` as the card showed it.
    /// - Returns: False, nothing allowed, when the commands or the scripts changed since they were shown.
    @discardableResult
    package func allowWorkspaceCommands(shown: WorkspaceCommands) async -> Bool {
        // What is allowed is compared with the files as they are now, not as last read.
        guard await reload() else { return false }
        let settings = snapshot()
        guard let pending = settings.pending, Self.normalized(pending.commands) == Self.normalized(shown) else {
            return false
        }
        let commands = pending.commands
        let keptInDrakkar = settings.source == .drakkar
        let approves =
            (keptInDrakkar || !hasCommandUnseen(in: commands, besides: pending.waiting))
            && changedFiles(of: commands).isEmpty
        updatePreferences { entry in
            if keptInDrakkar {
                entry.setupCommand = commands.setup
                entry.teardownCommand = commands.teardown
                entry.fullSetupCommand = commands.fullSetup
                entry.commandsCheckScripts = true
            }
            entry.pendingCommands = nil
            if approves { entry.approve(commands) }
        }
        revision += 1
        await delegate?.settleSetupQuestions()
        return true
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
        guard await reload() else { return false }
        let settings = snapshot()
        guard !settings.changedScripts.isEmpty, settings.approvable == shown else {
            // The card shows what the refused Allow did not approve.
            revision += 1
            return false
        }
        updatePreferences { $0.approvedCommands.append(shown) }
        revision += 1
        await delegate?.approveSetup(asking: shown)
        return true
    }

    /// Allow in Workspace settings while the user edits commands that wait for it: applies what the box
    /// shows, the user's text where they edited a command and the waiting one elsewhere.
    ///
    /// An edited command becomes the user's own, as Done makes it, and no longer waits; the others that wait are
    /// approved as shown, together with the edited ones, as one set checked against the scripts of
    /// `.drakkar/workspace/` as they are now, unless those changed since the user last approved commands: the set then
    /// asks "Run this setup?". With every one edited nothing new is approved: Allow only saves them. An edit of a
    /// command that does not wait, or one that matches the shown text, is not the box's and is left to Done.
    /// Open questions then follow what Allow left (``WorkspaceSetups/settleSetupQuestions()``), which approves
    /// nothing: not the text the user replaced.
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
        guard await reload() else { return false }
        return await allowEdited(shown: shown, edited: edited)
    }

    /// ``allowWorkspaceCommands(shown:edited:)`` once the files were read again.
    private func allowEdited(shown: WorkspaceCommands, edited: [PendingWorkspaceCommands.Command: String]) async -> Bool
    {
        let settings = snapshot()
        guard let pending = settings.pending, Self.normalized(pending.commands) == Self.normalized(shown) else {
            return false
        }
        let typed = edited.filter { command, text in
            pending.waiting.contains(command) && !Self.sameText(text, shown.text(of: command))
        }
        guard !typed.isEmpty else { return await allowWorkspaceCommands(shown: shown) }
        guard settings.source == .drakkar else { return false }
        let text = { (command: PendingWorkspaceCommands.Command) -> String? in
            guard let typedText = typed[command] else { return pending.commands.text(of: command) }
            return WorkspaceConfig.normalizedCommand(typedText)
        }
        let commands = WorkspaceCommands(
            setup: text(.setup),
            teardown: text(.teardown),
            fullSetup: text(.fullSetup),
            files: pending.commands.files
        )
        let keepsNewText = !pending.waiting.subtracting(typed.keys).isEmpty
        let approves = keepsNewText && changedFiles(of: commands).isEmpty
        updatePreferences { entry in
            for command in pending.waiting { entry[keyPath: Self.own(command)] = text(command) }
            guard keepsNewText else {
                // As Done: an allowed command left as it was is still checked, now beside the typed ones.
                let allowedLeft = PendingWorkspaceCommands.Command.allCases.contains { command in
                    typed[command] == nil && WorkspaceConfig.normalizedCommand(entry[keyPath: Self.own(command)]) != nil
                }
                entry.commandsCheckScripts = entry.commandsCheckScripts && allowedLeft
                entry.pendingCommands = entry.pendingCommands?.without(pending.waiting)
                return
            }
            entry.commandsCheckScripts = true
            entry.pendingCommands = nil
            if approves { entry.approve(commands) }
        }
        revision += 1
        if typed[.setup] != nil { delegate?.promoteSharedDatabaseStrips() }
        await delegate?.settleSetupQuestions()
        return true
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
}
