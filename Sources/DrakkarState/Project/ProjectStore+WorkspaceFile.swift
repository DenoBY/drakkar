import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension ProjectStore {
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
            notice = .failure(title: "Not changed", detail: "The git folder of \(project.name) was not found.")
            return false
        }
        if sharing == .keptLocal, await drakkarFolder().isTracked == true {
            notice = .failure(title: "Not changed", detail: Self.trackedFolderReason)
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
            notice = .failure(title: "Not changed", detail: Self.fileMessage(of: error))
            return false
        }
    }

    /// Why Kept local is not offered for a `.drakkar/workspace/` git already tracks files in.
    package static let trackedFolderReason =
        "Git already tracks files in .drakkar/workspace/, so it can’t be kept local."

    /// What the project's `.drakkar/workspace/` holds, and whether git tracks any of it.
    package func drakkarFolder() async -> DrakkarFolderFiles {
        await services.workspaceFiles.drakkarFolder(in: project.root)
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
        if app?.preferences(for: project.root).drakkarFolderKeptLocal == true { return .keptLocal }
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
        let settings = workspaceSettings()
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
            try await writeWorkspaceConfig(.create(config))
        } catch WorkspaceFilesError.configExists {
            notice = .failure(
                title: "Not saved",
                detail: "\(WorkspaceConfig.relativePath) already exists; Drakkar does not overwrite it."
            )
            return false
        } catch {
            notice = .failure(title: "Not saved", detail: Self.fileMessage(of: error))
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
        guard let scripts = try? await readWorkspaceSettingsFiles().scripts else { return true }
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
            let read = try await readWorkspaceSettingsFiles()
            guard let held = try read.configToChange() else { return false }
            bytes = held
            files = read.scripts
            config = try WorkspaceConfig.decode(bytes)
        } catch {
            notice = .failure(title: "Not moved", detail: Self.fileMessage(of: error))
            return false
        }
        // Kept local is remembered, so moving to the project again starts on it.
        let wasKeptLocal = await workspaceFileSharing() == .keptLocal
        let before = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        let removals = workspaceSettings().pending?.removals ?? []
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
            try await writeWorkspaceConfig(.remove(expecting: bytes))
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
            notice = .failure(title: "Not moved", detail: Self.fileMessage(of: error))
            return false
        }
        setupCommand = app?.preferences(for: project.root).setupCommand
        if wasKeptLocal { updatePreferences { $0.drakkarFolderKeptLocal = true } }
        // Scripts git does not track stay on this Mac, out of git again; tracked ones stay in git.
        await keepDrakkarFolderOutOfGit()
        workspaceConfigRevision += 1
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

    /// Reads which of `paths`, lines of the copy list, may be synced, which presets the main checkout
    /// has and git ignores, which of both git sees, and which files git sees of each of `copied`, for the
    /// copy list of Workspace settings.
    ///
    /// In a folder of several repositories that is no repository itself, every line naming one path may be
    /// synced and every preset counts as ignored: a workspace takes them as its own copies, and no git sees them.
    ///
    /// - Parameters:
    ///   - paths: Lines of the copy list of both modes, as the list keeps them.
    ///   - copied: The copied lines of the list, in order: their files are found as a workspace's copy
    ///     finds them (``WorkspaceFileTools/visibleCopyPaths(_:in:)``).
    /// - Returns: The facts; when git cannot tell what it ignores, no line may be synced, no preset is
    ///   ignored and none is visible to git.
    package func copyListFacts(for paths: [String], copied: [String] = []) async -> CopyListFacts {
        let root = project.root
        let lines = paths.filter(WorkspaceCopyList.namesOnePath)
        let allPresets = services.agents.presets
        let presets = allPresets.map(\.path)
        let asked = lines.map(WorkspaceCopyList.normalizedPath) + presets
        let plain = isPlainRoot
        let files = services.workspaceFiles
        let settingsFiles = services.workspaceSettings
        async let askedIgnored = plain ? Set(asked) : files.ignoredPaths(asked, in: root)
        async let askedVisible = plain ? [] : files.visibleToGit(asked, in: root)
        async let copiedVisible = plain || copied.isEmpty ? [:] : files.visibleCopyPaths(copied, in: root) ?? [:]
        // A machine that cannot be asked finds nothing: the presets show no count.
        async let presetMatches = (try? settingsFiles.copyMatches(presets, in: root)) ?? [:]
        let (ignored, visible, copyVisible, found) = await (askedIgnored, askedVisible, copiedVisible, presetMatches)
        // Read after the awaits: the marks are those of the settings now.
        let settings = workspaceSettings()
        return CopyListFacts(
            syncable: Set(lines.filter { ignored.contains(WorkspaceCopyList.normalizedPath($0)) }),
            presets: allPresets.map { preset in
                PresetFacts(
                    preset: preset,
                    exists: found[preset.path].map { $0 != .notFound } ?? false,
                    isIgnored: ignored.contains(preset.path)
                )
            },
            visibleToGit: visible,
            copyVisibleToGit: copyVisible,
            awaitingAllow: visible.intersection(settings.pendingSync),
            copyAwaitingAllow: Set(settings.pendingCopy.filter { copyVisible[$0] != nil })
        )
    }

    /// Reads the synced lines an agent saved that still wait for the user's Allow: marked
    /// (``WorkspaceSettingsSnapshot/pendingSync``), and git still sees them.
    ///
    /// - Returns: The paths in the order of the copy list; none when git cannot tell.
    package func syncAwaitingAllow() async -> [String] {
        let marked = workspaceSettings().pendingSync
        guard !marked.isEmpty, !isPlainRoot else { return [] }
        let visible = await services.workspaceFiles.visibleToGit(marked, in: project.root)
        // Re-read after await: the settings may have changed meanwhile.
        return workspaceSettings().pendingSync.filter(visible.contains)
    }

    /// Reads the copied lines an agent saved that still wait for the user's Allow, with the files of each
    /// git sees: marked (``WorkspaceSettingsSnapshot/pendingCopy``), and git still sees any.
    ///
    /// - Returns: The lines in the order of the copy list; none when git cannot tell.
    package func copyAwaitingAllow() async -> [CopyLinePaths] {
        var settings = workspaceSettings()
        guard !settings.pendingCopy.isEmpty, !isPlainRoot else { return [] }
        var copied = settings.copy
        var visible = await services.workspaceFiles.visibleCopyPaths(copied, in: project.root) ?? [:]
        // Re-read after await: each line's files depend on the whole list, which may have changed meanwhile.
        settings = workspaceSettings()
        while settings.copy != copied {
            copied = settings.copy
            visible = await services.workspaceFiles.visibleCopyPaths(copied, in: project.root) ?? [:]
            settings = workspaceSettings()
        }
        return settings.pendingCopy.compactMap { line in visible[line].map { CopyLinePaths(line: line, paths: $0) } }
    }

    /// Allow of a project's box: applies its commands waiting for Allow and keeps its lines that wait out
    /// of git on this Mac (``ignoreOnThisMac(_:)``, ``ignoreOnThisMac(copyLine:paths:)``), each exactly as
    /// the box showed them.
    ///
    /// A command the user edited and did not save yet is saved as theirs, the others are approved
    /// (``allowWorkspaceCommands(shown:edited:)``). A line that waits now but was not shown, such as one an
    /// agent saved since, stays waiting. A copied line hides the files the box named, not those found now:
    /// one that appeared since is the user's to see.
    ///
    /// - Parameters:
    ///   - commands: ``WorkspaceSettingsSnapshot/pending`` as the box showed it; `nil` when it showed none.
    ///   - edited: The text the box showed in place of each waiting command the user edited.
    ///   - sync: The paths the box showed as waiting (``syncAwaitingAllow()``).
    ///   - copy: The copied lines the box showed as waiting, with their files (``copyAwaitingAllow()``).
    /// - Returns: False when the commands changed since they were shown, nothing done then, or a path
    ///   could not be written to `info/exclude`, with a notice.
    @discardableResult
    package func allowWaitingSettings(
        commands: WorkspaceCommands?,
        edited: [PendingWorkspaceCommands.Command: String] = [:],
        sync: [String],
        copy: [CopyLinePaths] = []
    ) async -> Bool {
        if let commands {
            guard await allowWorkspaceCommands(shown: commands, edited: edited) else { return false }
        }
        var ignored = true
        if !sync.isEmpty {
            let waiting = Set(await syncAwaitingAllow())
            for path in sync.map(WorkspaceCopyList.normalizedPath) where waiting.contains(path) {
                if await !ignoreOnThisMac(path) { ignored = false }
            }
        }
        for shown in copy where workspaceSettings().pendingCopy.contains(shown.line) {
            if await !ignoreOnThisMac(copyLine: shown.line, paths: shown.paths) { ignored = false }
        }
        return ignored
    }

    /// Ignore on this Mac: adds `/<path>` to the repository's `info/exclude`, so git ignores the synced
    /// root and new workspaces get it; nothing is committed and `.gitignore` stays as it is.
    ///
    /// Drakkar writes such a line only here, when the user asks: the file is shared by every worktree,
    /// so the line hides the path in the main checkout too. A path an agent saved no longer waits for Allow.
    ///
    /// - Parameter path: A synced root of the copy list, such as `CLAUDE.local.md`.
    /// - Returns: False, with a notice, when the file could not be written.
    @discardableResult
    package func ignoreOnThisMac(_ path: String) async -> Bool {
        let path = WorkspaceCopyList.normalizedPath(path)
        do {
            try await services.workspaceFiles.ignoreOnThisMac(path, in: project.root)
        } catch {
            notice = .failure(title: "Not ignored", detail: Self.fileMessage(of: error))
            return false
        }
        if app?.preferences(for: project.root).pendingLines.contains(path) == true {
            updatePreferences { $0.pendingLines.removeAll { $0 == path } }
        }
        workspaceConfigRevision += 1
        return true
    }

    /// Ignore on this Mac of a copied line: hides the files git sees of it.
    ///
    /// Adds `/<path>` for each of them to the repository's `info/exclude`, as ``ignoreOnThisMac(_:)`` does for a synced
    /// root. The line itself is not written: for `.env*` a tracked `.env.example` stays in git, and a file it finds
    /// later is seen again.
    ///
    /// The line, if an agent saved it, no longer waits for Allow once every path is written.
    ///
    /// - Parameters:
    ///   - line: The copied line, as the list keeps it.
    ///   - paths: Its files git sees as the list showed them (``CopyListFacts/visiblePaths(copyLine:)``).
    /// - Returns: False, with a notice, when a path could not be written; those before it stay written.
    @discardableResult
    package func ignoreOnThisMac(copyLine line: String, paths: [String]) async -> Bool {
        for path in paths {
            do {
                try await services.workspaceFiles.ignoreOnThisMac(path, in: project.root)
            } catch {
                notice = .failure(title: "Not ignored", detail: Self.fileMessage(of: error))
                workspaceConfigRevision += 1
                return false
            }
        }
        if app?.preferences(for: project.root).pendingLines.contains(line) == true {
            updatePreferences { $0.pendingLines.removeAll { $0 == line } }
        }
        workspaceConfigRevision += 1
        return true
    }

    /// Ignore everywhere on this place's machine: hides the shared line `line` from git there, as
    /// ``ignoreOnThisMac(_:)`` does for a synced line and ``ignoreOnThisMac(copyLine:paths:)`` for the files of a
    /// copied one git sees on this machine, which may differ from those of the machine the list showed.
    ///
    /// - Parameters:
    ///   - line: The shared line, as the list keeps it.
    ///   - mode: Its mode.
    /// - Returns: False, with a notice, when git could not tell the files of a copied line or a path could not be
    ///   written.
    @discardableResult
    package func ignoreSharedLine(_ line: String, mode: CopyMode) async -> Bool {
        switch mode {
        case .sync:
            return await ignoreOnThisMac(line)
        case .copy:
            let copied = workspaceSettings().copy
            guard let visible = await services.workspaceFiles.visibleCopyPaths(copied, in: project.root) else {
                notice = .failure(title: "Not ignored", detail: "Git could not tell which files \(line) brings.")
                return false
            }
            return await ignoreOnThisMac(copyLine: line, paths: visible[line] ?? [])
        }
    }

    /// What each copy pattern finds in the main checkout, for the list of Workspace settings.
    package func copyMatches(_ patterns: [String]) async -> [String: CopyMatch] {
        // A machine that cannot be asked finds nothing: the list shows no counts.
        (try? await services.workspaceSettings.copyMatches(patterns, in: project.root)) ?? [:]
    }

    /// What the copy pattern `pattern`, a glob in its last step such as `.env*`, finds in the main checkout, by path
    /// from its root, as ``copyMatches(_:)`` counts it; none when the folder it looks in is not there.
    ///
    /// - Throws: What the machine threw when it could not list the folder: `HostError`, `ProjectFilesError`.
    package func copyPatternPaths(_ pattern: String) async throws -> [String] {
        var steps = WorkspaceCopyList.normalizedPath(pattern).split(separator: "/").map(String.init)
        guard let name = steps.popLast() else { return [] }
        guard let client = placeClient else { throw HostError.offline }
        let folder = steps.joined(separator: "/")
        let url = folder.isEmpty ? project.root : project.root.appending(path: folder, directoryHint: .isDirectory)
        let entries: [FolderEntry]
        do {
            entries = try await HostProjectFiles(client: client).entries(of: url)
        } catch ProjectFilesError.notFound {
            return []
        }
        return entries.filter { fnmatch(name, $0.name, 0) == 0 }.map {
            folder.isEmpty ? $0.name : "\(folder)/\($0.name)"
        }
        .sorted()
    }

    /// What lies directly in the folder `folder` of the main checkout, such as `.claude`, by name, true for a folder:
    /// git's own folder and a git worktree in it, such as an agent's copy, left out; empty when the folder is not
    /// there.
    ///
    /// - Returns: `nil` when the machine could not tell.
    package func entries(inSettingsFolder folder: String) async -> [String: Bool]? {
        guard let client = placeClient else { return nil }
        let files = HostProjectFiles(client: client)
        let url = project.root.appending(path: folder, directoryHint: .isDirectory)
        let entries: [FolderEntry]
        do {
            entries = try await files.entries(of: url)
        } catch ProjectFilesError.notFound {
            return [:]
        } catch {
            return nil
        }
        var found: [String: Bool] = [:]
        for entry in entries where entry.name != ".git" && !entry.isLoop {
            if entry.isFolder {
                // A worktree's `.git` is a file: an agent's copy is never one of the files every machine shares.
                let git = url.appending(path: entry.name, directoryHint: .isDirectory).appending(path: ".git")
                let kind: FileKind?
                do {
                    kind = try await files.kind(of: git)
                } catch {
                    return nil
                }
                if kind == .file { continue }
            }
            found[entry.name] = entry.isFolder
        }
        return found
    }

    /// Opens a new tab of the default agent in the main checkout that starts with `prompt` already sent.
    ///
    /// - Returns: The pane of the new tab.
    @discardableResult
    package func startSetupAssistant(prompt: String) -> PaneModel {
        mode = .workspaces
        let tab = addTab(in: main.path, kind: .defaultAgent, start: .request(sessionID: UUID(), prompt: prompt))
        tab.rename("workspace setup")
        // `addTab` always puts one pane in the new tab.
        return tab.orderedPanes[0]
    }

    static func fileMessage(of error: any Error) -> String {
        if case WorkspaceFilesError.changedMeanwhile = error {
            return "\(WorkspaceConfig.relativePath) changed meanwhile, so it was left as it is."
        }
        if error is DecodingError {
            return "\(WorkspaceConfig.relativePath) is not a JSON object, so it was left as it is."
        }
        if case WorkspaceFilesError.writeFailed(let path, let reason) = error {
            return "Could not write \((path as NSString).abbreviatingWithTildeInPath): \(reason)"
        }
        if case WorkspaceFilesError.readFailed(let path, let reason) = error {
            return
                "Could not read \((path as NSString).abbreviatingWithTildeInPath), so it was left as it was: \(reason)"
        }
        return ErrorText.of(error)
    }

    /// The repository's `info/exclude`; `nil` when git does not give it.
    func excludeFile() async -> URL? {
        do {
            return try await services.git.gitPath("info/exclude", in: project.root)
        } catch {
            Self.log.error("No git folder", error: error)
            return nil
        }
    }
}
