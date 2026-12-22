import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension WorkspaceSettingsState {
    /// Reads whether `.drakkar/workspace/` is kept out of git.
    package func workspaceFileSharing() async -> WorkspaceFileSharing {
        guard let exclude = await excludeFile() else { return .committed }
        let excluded = try? await services.workspaceSettings.excludedDrakkarFolder(excludeFile: exclude)
        return excluded?.isExcluded == true ? .keptLocal : .committed
    }

    /// Keeps `.drakkar/workspace/` out of git, or lets git see it again.
    ///
    /// A folder git already tracks files in is never kept out: the line would only hide new files there.
    ///
    /// - Returns: False, with a notice, when `info/exclude` could not be written or git tracks the folder.
    @discardableResult
    package func setWorkspaceFileSharing(_ sharing: WorkspaceFileSharing) async -> Bool {
        guard let exclude = await excludeFile() else {
            let project = model.project.name
            delegate?.notice = .failureNamingProject(
                title: "Not changed",
                detail: "The git folder of \(project) was not found.",
                project: project,
                detailUnderProject: "Its git folder was not found."
            )
            return false
        }
        if sharing == .keptLocal, await drakkarFolder().isTracked == true {
            delegate?.notice = .failure(title: "Not changed", detail: Self.trackedFolderReason)
            return false
        }
        do {
            try await services.workspaceSettings.edit(
                .drakkarFolder(excluded: sharing == .keptLocal),
                excludeFile: exclude
            )
            updatePreferences { $0.drakkarFolderKeptLocal = sharing == .keptLocal }
            return true
        } catch {
            delegate?.notice = .failure(title: "Not changed", detail: Self.fileMessage(of: error))
            return false
        }
    }

    /// Why Kept local is not offered for a `.drakkar/workspace/` git already tracks files in.
    package static let trackedFolderReason =
        "Git already tracks files in .drakkar/workspace/, so it can’t be kept local."

    /// What the project's `.drakkar/workspace/` holds, and whether git tracks any of it.
    package func drakkarFolder() async -> DrakkarFolderFiles {
        await services.workspaceFiles.drakkarFolder(in: root)
    }

    /// Keeps `.drakkar/workspace/` out of git while the settings are stored on this Mac.
    ///
    /// Adds `/.drakkar/workspace/` to `info/exclude` when there is no `.drakkar/workspace/workspace.json`, the folder
    /// has files and git tracks none of them; once git tracks a file there, takes that exact line out again. Runs when
    /// the project opens and after each save on this Mac. Only that line changes; every other line of the file, the
    /// user's own `.drakkar` ones too, stays as it is.
    ///
    /// - Returns: The folder as it was read.
    @discardableResult
    package func keepDrakkarFolderOutOfGit() async -> DrakkarFolderFiles {
        // The git folder first: the folder is read last, right before the line goes in, so a
        // `workspace.json` written meanwhile is seen.
        guard let exclude = await excludeFile() else { return await drakkarFolder() }
        let folder = await drakkarFolder()
        guard !folder.hasConfig else { return folder }
        do {
            switch folder.isTracked {
            case false? where folder.hasFiles:
                try await services.workspaceSettings.edit(.drakkarFolder(excluded: true), excludeFile: exclude)
            case true?:
                // Git tracks files there now: the line would hide every new script beside them.
                try await services.workspaceSettings.edit(.removeDrakkarLine, excludeFile: exclude)
            default:
                break
            }
        } catch {
            // The scripts then show as untracked in Review, which loses nothing.
            Self.log.error("Keeping .drakkar/workspace out of git failed", error: error)
        }
        return folder
    }

    /// Where "Move settings to the project?" starts: Kept local when the user last chose it, or keeps
    /// `.drakkar/workspace/` out of git with a line of their own; Committed otherwise.
    package func movingFolderSharing() async -> WorkspaceFileSharing {
        if app?.preferencesApp.preferences(for: root).drakkarFolderKeptLocal == true { return .keptLocal }
        guard let exclude = await excludeFile() else { return .committed }
        let excluded = try? await services.workspaceSettings.excludedDrakkarFolder(excludeFile: exclude)
        return excluded?.byOwnLine == true ? .keptLocal : .committed
    }

    /// Save as .drakkar/workspace/workspace.json…: writes Drakkar's setup, full setup, teardown and copy list to
    /// the repository.
    ///
    /// With `sharing`, `.drakkar/workspace/` is then kept out of git or let into it, as "Move settings to the
    /// project?" chose; without, `info/exclude` stays as it is.
    ///
    /// A new text waiting for Allow goes to the file in place of the user's own and keeps waiting: the
    /// preferences keep it and its author, and the file's commands, the user's others included, run
    /// once allowed. A command waiting to go is what runs, so the file gets it and it keeps waiting.
    /// Without a new text the commands are the user's own, so their text is approved at once
    /// and the next workspace does not ask about them; allowed ones only while `.drakkar/workspace/`'s scripts
    /// are still the ones allowed.
    ///
    /// - Returns: False, with a notice, when the file exists or could not be written.
    @discardableResult
    package func saveWorkspaceFile(sharing: WorkspaceFileSharing? = nil) async -> Bool {
        let settings = snapshot()
        guard settings.source == .drakkar else { return false }
        let config = WorkspaceConfig(
            setup: settings.setup,
            teardown: settings.teardown,
            fullSetup: settings.fullSetup,
            // The machine's own list: the shared lines stay in Drakkar, the same on every machine.
            copy: settings.own.copied,
            sync: settings.own.synced,
            removedPresets: settings.own.removedPresets.isEmpty ? nil : settings.own.removedPresets
        )
        do {
            try await writeConfig(.create(config))
        } catch WorkspaceFilesError.configExists {
            delegate?.notice = .failure(
                title: "Not saved",
                detail: "\(WorkspaceConfig.relativePath) already exists; Drakkar does not overwrite it."
            )
            return false
        } catch {
            delegate?.notice = .failure(title: "Not saved", detail: Self.fileMessage(of: error))
            return false
        }
        // The file is written either way; a failure here leaves a notice and the line as it was.
        if let sharing { await setWorkspaceFileSharing(sharing) }
        // A removal saved before they held their text stands against the file only with the text it now has.
        let written = PendingWorkspaceCommands.Command.allCases.reduce(
            into: [PendingWorkspaceCommands.Command: String]()
        ) { texts, command in
            texts[command] = WorkspaceConfig.normalizedCommand(
                command.pick(setup: config.setup, teardown: config.teardown, fullSetup: config.fullSetup)
            )
        }
        updatePreferences { $0.pendingCommands = $0.pendingCommands?.holdingRemovedTexts(written) }
        guard !settings.waitsForNewText, settings.isApproved else { return true }
        // The scripts are read again after the write: allowed commands must still be what runs.
        guard let scripts = try? await readFiles().scripts else { return true }
        let commands = WorkspaceCommands(
            setup: config.setup,
            teardown: config.teardown,
            fullSetup: config.fullSetup,
            files: scripts
        )
        if let allowed = settings.approvable, allowed.files != commands.files { return true }
        updatePreferences { entry in
            if !entry.approvedCommands.contains(commands) { entry.approvedCommands.append(commands) }
        }
        return true
    }

    /// Moves the settings of `.drakkar/workspace/workspace.json` to this Mac and deletes the file.
    ///
    /// The file's copy list, both modes and the presets removed, becomes Drakkar's. Its commands become the project's
    /// own when the user approved them as they are, still checked against `.drakkar/workspace/`'s scripts. Otherwise
    /// each command stays the user's only when it is the user's own text kept on this Mac, checked as it was; any other
    /// waits for Allow, never runs as the user's. A command waiting to go that became the user's keeps waiting, by its
    /// author; one that waits for Allow as moved from the file no longer goes, as it did not run: Allow answers for its
    /// text. The file is deleted only while it holds the bytes read. Scripts in `.drakkar/workspace/` git does not
    /// track are kept out of git again (``keepDrakkarFolderOutOfGit()``); tracked ones stay as they are.
    ///
    /// - Returns: False, with a notice and the preferences as they were, when the file could not be
    ///   read or deleted or changed meanwhile.
    @discardableResult
    package func moveWorkspaceSettingsToThisMac() async -> Bool {
        let bytes: Data
        let config: WorkspaceConfig
        let files: [String: String]
        do {
            let read = try await readFiles()
            guard let held = try read.configToChange() else { return false }
            bytes = held
            files = read.scripts
            config = try WorkspaceConfig.decode(bytes)
        } catch {
            delegate?.notice = .failure(title: "Not moved", detail: Self.fileMessage(of: error))
            return false
        }
        // Kept local is remembered, so moving to the project again starts on it.
        let wasKeptLocal = await workspaceFileSharing() == .keptLocal
        let before = preferences
        let removals = snapshot().pending?.removals ?? []
        let setup = WorkspaceConfig.normalizedCommand(config.setup)
        let teardown = WorkspaceConfig.normalizedCommand(config.teardown)
        let fullSetup = WorkspaceConfig.normalizedCommand(config.fullSetup)
        let isApproved = before.approvedCommands.contains(
            WorkspaceCommands(setup: config.setup, teardown: config.teardown, fullSetup: config.fullSetup, files: files)
        )
        // Unapproved, a command is still the user's when it is their text: Save as… wrote it there.
        let own = PendingWorkspaceCommands.Command.allCases.filter { command in
            let text = command.pick(setup: setup, teardown: teardown, fullSetup: fullSetup)
            let kept = command.pick(
                setup: before.setupCommand,
                teardown: before.teardownCommand,
                fullSetup: before.fullSetupCommand
            )
            return text == nil || text == WorkspaceConfig.normalizedCommand(kept)
        }
        updatePreferences { entry in
            if config.copy != nil || config.sync != nil {
                let copy = config.copy ?? []
                entry.copyPaths = copy == services.agents.defaultCopy ? nil : copy
                entry.syncPaths = config.sync
                entry.removedPresets = config.removedPresets ?? []
            }
            entry.setupCommand = nil
            entry.teardownCommand = nil
            entry.fullSetupCommand = nil
            entry.pendingCommands = nil
            entry.commandsCheckScripts = false
            guard setup != nil || teardown != nil || fullSetup != nil else { return }
            if isApproved {
                entry.setupCommand = setup
                entry.teardownCommand = teardown
                entry.fullSetupCommand = fullSetup
                entry.commandsCheckScripts = true
                // Approved as the file wrote them; Drakkar keeps them trimmed.
                let kept = WorkspaceCommands(setup: setup, teardown: teardown, fullSetup: fullSetup, files: files)
                if !entry.approvedCommands.contains(kept) { entry.approvedCommands.append(kept) }
                entry.pendingCommands = Self.carrying(removals, of: before.pendingCommands, into: nil)
            } else {
                for command in own {
                    entry[keyPath: Self.own(command)] = command.pick(
                        setup: setup,
                        teardown: teardown,
                        fullSetup: fullSetup
                    )
                }
                // Allowed rather than typed, the user's command is checked against the scripts as before.
                entry.commandsCheckScripts =
                    before.commandsCheckScripts
                    && (entry.setupCommand != nil || entry.teardownCommand != nil || entry.fullSetupCommand != nil)
                entry.pendingCommands = PendingWorkspaceCommands(
                    by: .projectFile,
                    setup: setup,
                    teardown: teardown,
                    fullSetup: fullSetup,
                    waiting: Set(PendingWorkspaceCommands.Command.allCases).subtracting(own)
                )
                entry.pendingCommands = Self.carrying(
                    removals.intersection(own),
                    of: before.pendingCommands,
                    into: entry.pendingCommands
                )
            }
        }
        do {
            try await writeConfig(.remove(expecting: bytes))
        } catch {
            updatePreferences { entry in
                entry.copyPaths = before.copyPaths
                entry.syncPaths = before.syncPaths
                entry.removedPresets = before.removedPresets
                entry.setupCommand = before.setupCommand
                entry.teardownCommand = before.teardownCommand
                entry.fullSetupCommand = before.fullSetupCommand
                entry.pendingCommands = before.pendingCommands
                entry.commandsCheckScripts = before.commandsCheckScripts
                entry.approvedCommands = before.approvedCommands
            }
            delegate?.notice = .failure(title: "Not moved", detail: Self.fileMessage(of: error))
            return false
        }
        if wasKeptLocal { updatePreferences { $0.drakkarFolderKeptLocal = true } }
        // Scripts git does not track stay on this Mac, out of git again; tracked ones stay in git.
        await keepDrakkarFolderOutOfGit()
        revision += 1
        return true
    }

    /// `pending` with `commands` waiting to go as they did in `moved`: by the same author, over the same text.
    private static func carrying(
        _ commands: Set<PendingWorkspaceCommands.Command>,
        of moved: PendingWorkspaceCommands?,
        into pending: PendingWorkspaceCommands?
    ) -> PendingWorkspaceCommands? {
        guard let moved else { return pending }
        return PendingWorkspaceCommands.Command.allCases.reduce(pending) { result, command in
            guard commands.contains(command), let author = moved.author(of: command) else { return result }
            return .waiting(command, as: nil, removing: moved.removedText(of: command), by: author, besides: result)
        }
    }

    static func fileMessage(of error: any Error) -> String {
        if error is DecodingError {
            return "\(WorkspaceConfig.relativePath) is not a JSON object, so it was left as it is."
        }
        return ErrorText.of(error)
    }

    /// The repository's `info/exclude`; `nil` when git does not give it.
    func excludeFile() async -> URL? {
        do {
            return try await services.git.gitPath("info/exclude", in: root)
        } catch {
            Self.log.error("No git folder", error: error)
            return nil
        }
    }

    /// Returns whether `path` may be a file of workspace settings: a settings file, an agent's copy-list file, or
    /// what is in or above a `.drakkar/workspace/`, whose scripts approvals hold.
    func mayHold(_ path: String) -> Bool {
        let folder = "/" + WorkspaceConfig.folderPath
        return path.contains(folder + "/") || path.hasSuffix(folder) || path.hasSuffix("/" + DrakkarFolder.name)
            || services.agents.copyListFiles.contains { path.hasSuffix("/" + $0) } || isRootEnvFile(path)
    }

    /// True for a `.env` file of the project's root, which the machine reads with the workspace settings.
    private func isRootEnvFile(_ path: String) -> Bool {
        let file = URL(filePath: path)
        return SharedDatabaseWarning.isEnvFile(file.lastPathComponent)
            && PathKey.normalized(file.deletingLastPathComponent()) == PathKey.normalized(model.project.root)
    }
}
