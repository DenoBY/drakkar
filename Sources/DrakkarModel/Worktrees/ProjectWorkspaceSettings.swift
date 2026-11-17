#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Who wrote the commands "Run this setup?" asks about.
package enum SetupOrigin: Sendable, Hashable, Codable {
    /// The repository's `.drakkar/workspace/workspace.json`.
    case repository
    /// An agent saved them in Drakkar.
    case agent(AgentKind)
    /// They were moved from `.drakkar/workspace/workspace.json` to this Mac before the user approved them.
    case projectFile
    /// The user allowed them on this Mac, and the scripts in `.drakkar/workspace/` changed since.
    case thisMac
}

/// The workspace settings a project uses: from the repository's files, else from Drakkar's preferences.
package struct ProjectWorkspaceSettings: Sendable, Hashable {
    /// Where the setup, teardown and full setup commands come from.
    package enum CommandSource: Sendable, Hashable {
        /// `.drakkar/workspace/workspace.json`: the commands run only once the user approves exactly this text.
        case repository(WorkspaceCommands)
        /// ``ProjectPreferences/pendingCommands`` with a new text: saved in Drakkar by someone else, the
        /// commands, one waiting to go still among them, run only once the user approves exactly this text,
        /// as the repository's do.
        case awaitingAllow(WorkspaceCommands, by: PendingWorkspaceCommands.Author)
        /// Drakkar's own commands the user allowed rather than typed (``ProjectPreferences/commandsCheckScripts``):
        /// they run only with the scripts in `.drakkar/workspace/` they were approved with.
        case checked(WorkspaceCommands)
        /// Typed by the user in Drakkar: they run without asking.
        case preferences

        /// The commands with the fingerprints of `.drakkar/workspace/` that must be in
        /// ``ProjectPreferences/approvedCommands`` for them to run; `nil` for the user's own.
        package var approvable: WorkspaceCommands? {
            switch self {
            case .repository(let commands), .awaitingAllow(let commands, _), .checked(let commands): commands
            case .preferences: nil
            }
        }

        /// Who wrote the commands, for "Run this setup?".
        package var origin: SetupOrigin {
            switch self {
            case .awaitingAllow(_, .agent(let agent)): .agent(agent)
            case .awaitingAllow(_, .projectFile): .projectFile
            case .checked: .thisMac
            case .repository, .preferences: .repository
            }
        }
    }

    package var setup: String?
    package var teardown: String?
    /// The command that brings a workspace to the full setup when the user or the agent asks.
    package var fullSetup: String?
    /// Patterns in gitignore syntax of the untracked files copied into a new workspace: the shared lines and the
    /// machine's own.
    package var copy: [String]
    /// Paths synced into new workspaces, normalized (``WorkspaceCopyList/synced``): the shared and the own.
    package var sync: [String]
    /// Presets the user removed from the copy list, shared or own.
    package var removedPresets: [String]
    /// The lines every machine of the project keeps the same, which ``copy`` and ``sync`` begin with.
    package var shared = SharedCopyList()
    /// The lines an agent asked every machine to keep the same that wait for the user's Allow
    /// (``ProjectPreferences/pendingSharedList``), without those shared since: not in ``copy``, ``sync`` or
    /// ``shared``.
    package var pendingShared = SharedCopyList()
    /// The machine's own list as read, without the shared lines: from its file, its agent's copy-list file or its
    /// preferences.
    package var own: WorkspaceCopyList
    package var commandSource: CommandSource
    /// What waits for the user's Allow, as the box shows it; ``setup``, ``teardown`` and ``fullSetup`` are
    /// what runs meanwhile.
    package var awaiting: WorkspaceCommandsAwaitingAllow?
    /// True when the copy list, both modes, comes from `.drakkar/workspace/workspace.json` or an agent's copy-list
    /// file.
    package var copyFromRepository: Bool
    /// The agent's copy-list file the list was read from (``AgentProfile/copyListFile``), such as
    /// `.worktreeinclude`; `nil` for a list from `.drakkar/workspace/workspace.json` or the preferences.
    package var copyListFile: String?
    /// Every agent's presets of the copy list (``AgentRegistry/presets``).
    package var presets: [SyncPreset]

    package init(
        setup: String? = nil,
        teardown: String? = nil,
        fullSetup: String? = nil,
        copy: [String]? = nil,
        sync: [String] = [],
        removedPresets: [String] = [],
        commandSource: CommandSource = .preferences,
        copyFromRepository: Bool = false,
        agents: AgentRegistry
    ) {
        self.setup = setup
        self.teardown = teardown
        self.fullSetup = fullSetup
        self.copy = copy ?? agents.defaultCopy
        presets = agents.presets
        self.sync = sync
        self.removedPresets = removedPresets
        self.commandSource = commandSource
        self.copyFromRepository = copyFromRepository
        own = WorkspaceCopyList(
            copied: copy ?? agents.defaultCopy,
            synced: sync,
            removedPresets: removedPresets,
            presets: agents.presets
        )
    }

    /// The copy list with its modes, the shared lines and the machine's own.
    package var copyList: WorkspaceCopyList {
        WorkspaceCopyList(copied: copy, synced: sync, removedPresets: removedPresets, presets: presets)
    }

    /// The paths new workspaces and agent copies sync: the synced lines and the presets synced without
    /// a line (``WorkspaceCopyList/syncedRoots``).
    package var syncedRoots: [String] { copyList.syncedRoots }

    /// Returns the copied lines of the list that `marks` name (``ProjectPreferences/pendingLines``): an agent
    /// saved them while git saw their files, and what git still sees of those waits for the user's Allow,
    /// out of new workspaces and agent copies.
    package func markedCopyLines(_ marks: [String]) -> [String] {
        copyList.rows(marked: marks).filter { $0.mode == .copy }.map(\.path)
    }

    /// Returns the settings of a project, made of its files and its preferences.
    ///
    /// The copy list is the lines every machine shares (``ProjectPreferences/sharedCopyList``), then the machine's own
    /// without them; the own list comes from where it always did, as below.
    ///
    /// With `.drakkar/workspace/workspace.json` present its commands are the project's, even when it leaves one
    /// out; else each command waiting for Allow with a new text in place of the user's, else Drakkar's own.
    /// One waiting to go keeps running until Allow, so a save that only removes changes nothing that runs
    /// (``awaiting`` shows it); with nothing to remove it does not wait at all. The copy list
    /// is the file's `copy` and `sync`, else the first agent's copy-list file present
    /// (``AgentRegistry/copyListFiles``; copied lines only), else the preferences'
    /// lists, else ``AgentRegistry/defaultCopy``, without the patterns that name `.drakkar/workspace/`, which
    /// Drakkar brings itself. A list kept without `sync` is read as before lines had modes
    /// (``WorkspaceCopyList/init(stored:sync:removedPresets:agents:)``).
    ///
    /// A `workspace.json` that is no JSON object holds no settings: Drakkar's own apply, so a broken file does not
    /// stop New workspace.
    ///
    /// - Parameters:
    ///   - files: The project's files of workspace settings, as its host read them.
    ///   - preferences: What the user set in Drakkar for the project.
    ///   - agents: The agents whose files are the copy list's presets.
    /// - Returns: The commands, the copy list and where they come from.
    package static func read(
        _ files: WorkspaceSettingsFiles,
        preferences: ProjectPreferences,
        agents: AgentRegistry
    ) -> ProjectWorkspaceSettings {
        let config = files.config.flatMap { try? WorkspaceConfig.decode($0) }
        let include = files.copyList.map { (file: $0.file, patterns: WorkspaceConfig.copyListPatterns($0.text)) }
        let list: WorkspaceCopyList
        let fromRepository: Bool
        var listFile: String?
        if let config, config.copy != nil || config.sync != nil {
            list = WorkspaceCopyList(
                stored: config.copy ?? [],
                sync: config.sync,
                removedPresets: config.removedPresets,
                agents: agents
            )
            fromRepository = true
        } else if let include {
            list = WorkspaceCopyList(stored: include.patterns, sync: nil, removedPresets: nil, agents: agents)
            fromRepository = true
            listFile = include.file
        } else {
            list = WorkspaceCopyList(
                stored: preferences.copyPaths ?? agents.defaultCopy,
                sync: preferences.syncPaths,
                removedPresets: preferences.removedPresets,
                agents: agents
            )
            fromRepository = false
        }
        // `.drakkar/workspace/` comes along by itself: a pattern naming it would copy the folder Drakkar mirrors.
        let shared = preferences.sharedCopyList.map { shared in
            SharedCopyList(
                copy: WorkspaceConfig.withoutDrakkarFolder(shared.copy),
                sync: WorkspaceConfig.withoutDrakkarFolder(shared.sync),
                removedPresets: shared.removedPresets,
                drakkarFolder: shared.drakkarFolder
            )
        }
        let own = WorkspaceCopyList(
            copied: WorkspaceConfig.withoutDrakkarFolder(list.copied),
            synced: WorkspaceConfig.withoutDrakkarFolder(list.synced),
            removedPresets: list.removedPresets,
            presets: agents.presets
        ).without(shared ?? SharedCopyList())
        let joined = (shared ?? SharedCopyList()).joined(with: own)
        var settings = ProjectWorkspaceSettings(
            copy: joined.copied,
            sync: joined.synced,
            removedPresets: joined.removedPresets,
            copyFromRepository: fromRepository,
            agents: agents
        )
        settings.shared = shared ?? SharedCopyList()
        settings.pendingShared = SharedCopyList(
            // An ask written by an older or another machine's Drakkar is checked again: Allow must never share what
            // each machine keeps its own.
            rows: (preferences.pendingSharedList?.rows ?? []).filter { row in
                !settings.shared.contains(row.path) && !WorkspaceConfig.namesDrakkarFolder(row.path)
                    && WorkspaceCopyList.namesOnePath(row.path) && agents.machineOwn(row.path) == nil
            }
        )
        settings.own = own
        settings.copyListFile = listFile
        if let config {
            settings.setup = nonEmpty(config.setup)
            settings.teardown = nonEmpty(config.teardown)
            settings.fullSetup = nonEmpty(config.fullSetup)
            let commands = WorkspaceCommands(
                setup: config.setup,
                teardown: config.teardown,
                fullSetup: config.fullSetup,
                files: files.scripts
            )
            settings.commandSource = .repository(commands)
            settings.awaiting = preferences.pendingCommands.flatMap { pending in
                awaitingInFile(pending, file: commands, isApproved: preferences.approvedCommands.contains(commands))
            }
            return settings
        }
        let pending = preferences.pendingCommands.flatMap { removingOnlyWhatExists($0, preferences) }
        if let pending {
            settings.awaiting = WorkspaceCommandsAwaitingAllow(
                by: pending.by,
                commands: checkedCommands(
                    pending.command(.setup, else: preferences.setupCommand),
                    pending.command(.teardown, else: preferences.teardownCommand),
                    pending.command(.fullSetup, else: preferences.fullSetupCommand),
                    scripts: files.scripts
                ),
                waiting: pending.waiting
            )
        }
        if let pending, pending.hasNewText {
            // A command that does not wait is the user's, approved as one set with those that do.
            let commands = checkedCommands(
                pending.running(.setup, else: preferences.setupCommand),
                pending.running(.teardown, else: preferences.teardownCommand),
                pending.running(.fullSetup, else: preferences.fullSetupCommand),
                scripts: files.scripts
            )
            settings.take(commands)
            settings.commandSource = .awaitingAllow(commands, by: pending.by)
        } else if preferences.commandsCheckScripts {
            let commands = checkedCommands(
                preferences.setupCommand,
                preferences.teardownCommand,
                preferences.fullSetupCommand,
                scripts: files.scripts
            )
            settings.take(commands)
            settings.commandSource = .checked(commands)
        } else {
            settings.setup = nonEmpty(preferences.setupCommand)
            settings.teardown = nonEmpty(preferences.teardownCommand)
            settings.fullSetup = nonEmpty(preferences.fullSetupCommand)
        }
        return settings
    }

    /// Tells whether a project's workspaces are set up, so its first New workspace need not ask.
    ///
    /// They are with `.drakkar/workspace/workspace.json` or an agent's copy-list file in the project, or with a setup,
    /// a teardown, a full setup, a copy list, approved commands or commands waiting for Allow kept in Drakkar, or once
    /// the user answered the question.
    ///
    /// - Parameters:
    ///   - files: The project's files of workspace settings, as its host read them.
    ///   - preferences: What the user set in Drakkar for the project.
    /// - Returns: True when set up.
    package static func isSetUp(_ files: WorkspaceSettingsFiles, preferences: ProjectPreferences) -> Bool {
        if preferences.workspaceSetupAnswered || preferences.copyPaths != nil || preferences.syncPaths != nil
            || preferences.sharedCopyList != nil
            || !preferences.removedPresets.isEmpty || preferences.pendingCommands != nil
            || !preferences.approvedCommands.isEmpty || nonEmpty(preferences.setupCommand) != nil
            || nonEmpty(preferences.teardownCommand) != nil || nonEmpty(preferences.fullSetupCommand) != nil
        {
            return true
        }
        return !files.present.isEmpty
    }

    /// What of `pending` still stands against `.drakkar/workspace/workspace.json`, command by command; `nil` when
    /// nothing.
    ///
    /// A new text stands while the file holds it and the set is not approved yet: Run in "Run this setup?"
    /// answers it. A removal stands while the file holds the text it was saved over, approved or not, as
    /// only Allow takes the command out of the file.
    private static func awaitingInFile(
        _ pending: PendingWorkspaceCommands,
        file: WorkspaceCommands,
        isApproved: Bool
    ) -> WorkspaceCommandsAwaitingAllow? {
        let text = { (command: PendingWorkspaceCommands.Command) in
            command.pick(setup: file.setup, teardown: file.teardown, fullSetup: file.fullSetup)
        }
        let gone = PendingWorkspaceCommands.Command.allCases.filter { command in
            guard pending.waits(command) else { return false }
            let inFile = WorkspaceConfig.normalizedCommand(text(command))
            if pending.removes(command) {
                return inFile == nil || pending.removedText(of: command) != inFile
            }
            return isApproved || WorkspaceConfig.normalizedCommand(pending.command(command, else: nil)) != inFile
        }
        guard let left = pending.without(Set(gone)) else { return nil }
        let shown = { (command: PendingWorkspaceCommands.Command) in left.removes(command) ? nil : text(command) }
        return WorkspaceCommandsAwaitingAllow(
            by: left.by,
            commands: WorkspaceCommands(
                setup: shown(.setup),
                teardown: shown(.teardown),
                fullSetup: shown(.fullSetup),
                files: file.files
            ),
            waiting: left.waiting
        )
    }

    /// `pending` without the removals of commands the user does not have: nothing there to remove.
    private static func removingOnlyWhatExists(
        _ pending: PendingWorkspaceCommands,
        _ preferences: ProjectPreferences
    ) -> PendingWorkspaceCommands? {
        pending.without(
            Set(
                PendingWorkspaceCommands.Command.allCases.filter { command in
                    pending.removes(command) && nonEmpty(preferences[keyPath: ownCommand(command)]) == nil
                }
            )
        )
    }

    private static func ownCommand(
        _ command: PendingWorkspaceCommands.Command
    ) -> KeyPath<ProjectPreferences, String?> {
        command.pick(setup: \.setupCommand, teardown: \.teardownCommand, fullSetup: \.fullSetupCommand)
    }

    /// Drakkar's commands as an approval holds them: normalized, with the fingerprints of `.drakkar/workspace/`.
    private static func checkedCommands(
        _ setup: String?,
        _ teardown: String?,
        _ fullSetup: String?,
        scripts: [String: String]
    ) -> WorkspaceCommands {
        WorkspaceCommands(
            setup: WorkspaceConfig.normalizedCommand(setup),
            teardown: WorkspaceConfig.normalizedCommand(teardown),
            fullSetup: WorkspaceConfig.normalizedCommand(fullSetup),
            files: scripts
        )
    }

    private mutating func take(_ commands: WorkspaceCommands) {
        setup = commands.setup
        teardown = commands.teardown
        fullSetup = commands.fullSetup
    }

    private static func nonEmpty(_ command: String?) -> String? {
        guard let command, !command.trimming(.whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return command
    }
}
