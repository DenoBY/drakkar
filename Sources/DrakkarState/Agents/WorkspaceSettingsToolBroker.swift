import DrakkarCore
import DrakkarServices
import Foundation

/// Answers `save_workspace_settings` of Drakkar's MCP server (`WorkspaceSettingsMCPTools`).
///
/// The caller is only the pane named by `X-Drakkar-Agent` (`AppStore.place(ofAgent:)`); an unknown
/// pane gets an error result. The settings are those of that pane's project, saved where the project
/// keeps them. An agent's setup, full setup and teardown never become the user's own commands: on this Mac they go
/// to ``ProjectPreferences/pendingCommands``, each on its own, while one the agent left out or sent as
/// the user's text stays the user's; in `.drakkar/workspace.json` they run only once approved,
/// as the file's always do; either way they wait for Allow in Workspace settings. The copy list applies
/// at once, its copied and synced lines alike; a preset the agent does not name keeps its mode. A synced
/// line git does not ignore is not saved, nor is `.drakkar/`, which Drakkar keeps out of git or not and
/// brings itself; the answer names them. Each save is remembered
/// for Undo and shown as a notice, unless Workspace settings of the project are open and show it.
///
/// `workspace_settings` reads the settings, the last runs and the guide and changes nothing;
/// `run_workspace_setup` runs a setup the user allowed again, as Run again on the Setup failed strip does,
/// or the full setup, as Run full setup does.
@MainActor
final class WorkspaceSettingsToolBroker {
    weak var app: AppStore?
    /// Names and finds workspaces as the workspace tools do.
    let workspaces: AgentWorkspaceBroker
    /// How long `run_workspace_setup` waits for the setup before it answers that it still runs: within
    /// the MCP request's two minutes.
    var setupAnswerLimit: Duration = .seconds(100)

    init(app: AppStore, workspaces: AgentWorkspaceBroker) {
        self.app = app
        self.workspaces = workspaces
    }

    /// Where the calling agent runs, and which agent it is.
    struct Caller {
        let project: ProjectStore
        let tab: TabModel
        let agent: AgentKind
        var root: URL { project.project.root }
    }

    /// What a save changed: the Undo, `nil` when nothing changed, and the answer for the agent.
    private struct Saved {
        let undo: WorkspaceSettingsUndo?
        let note: String
    }

    /// Runs workspace settings tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: LSPAny], agentID: String) async -> MCPToolResult {
        guard let app, let place = app.place(ofAgent: agentID), place.pane.retirement == nil else {
            return .error("Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools.")
        }
        let caller = Caller(project: place.project, tab: place.tab, agent: place.pane.kind)
        switch tool {
        case WorkspaceSettingsMCPTools.saveWorkspaceSettings:
            let parsed: WorkspaceSettingsArguments
            switch WorkspaceSettingsArguments.parse(arguments) {
            case .success(let value): parsed = value
            case .failure(let error): return .error(error.message)
            }
            return await save(parsed, app: app, for: caller)
        case WorkspaceSettingsMCPTools.workspaceSettings:
            if let unknown = arguments.keys.sorted().first {
                return .error("`\(unknown)` is not an argument: \(tool) takes none.")
            }
            return await readSettings(app: app, for: caller)
        case WorkspaceSettingsMCPTools.runWorkspaceSetup:
            return await runSetup(arguments, for: caller)
        default:
            return .error("Drakkar has no tool \(tool).")
        }
    }

    private func save(_ arguments: WorkspaceSettingsArguments, app: AppStore, for caller: Caller) async
        -> MCPToolResult
    {
        var arguments = arguments
        var dropped: [String] = []
        var notSynced: [String] = []
        if case .set(let patterns) = arguments.copy {
            dropped = (patterns + arguments.synced).filter(WorkspaceConfig.namesDrakkarFolder)
            let candidates = arguments.synced.filter { !WorkspaceConfig.namesDrakkarFolder($0) }
            let ignored = await app.services.workspaceFiles.ignoredPaths(
                candidates.filter(WorkspaceCopyList.namesOnePath),
                in: caller.root
            )
            notSynced = candidates.filter { !WorkspaceCopyList.namesOnePath($0) || !ignored.contains($0) }
            arguments.copy = .set(patterns.filter { !WorkspaceConfig.namesDrakkarFolder($0) })
            arguments.synced = candidates.filter { !notSynced.contains($0) }
        }
        let saved: Saved
        let folderNote: String?
        do {
            // As `ProjectWorkspaceSettings.read`: a file that is a JSON object holds the settings.
            let bytes = try await WorkspaceFiles.readConfig(in: caller.root)
            if let bytes, let config = try? WorkspaceConfig.decode(bytes) {
                saved = try await saveToFile(arguments, config: config, bytes: bytes, app: app, for: caller)
                let sharing = await caller.project.workspaceFileSharing()
                folderNote = Self.fileFolderNote(await caller.project.drakkarFolder(), sharing: sharing)
            } else {
                saved = saveOnThisMac(arguments, app: app, for: caller)
                let folder = await caller.project.keepDrakkarFolderOutOfGit()
                folderNote = folder.isUntracked ? Self.carriedOnThisMac : nil
            }
        } catch {
            return .error(Self.text(of: error))
        }
        let note = [saved.note, folderNote].compactMap(\.self).joined(separator: " ")
        var json: [String: LSPAny] = ["note": .string(note)]
        if !dropped.isEmpty { json["dropped"] = .array(dropped.map(LSPAny.string)) }
        if !notSynced.isEmpty {
            json["not_synced"] = .array(
                notSynced.map { path in
                    .object(["path": .string(path), "reason": .string(Self.notSyncedReason(path))])
                }
            )
        }
        if let undo = saved.undo {
            caller.project.workspaceConfigRevision += 1
            let change = app.rememberWorkspaceSettings(undo, in: caller.root)
            notify(change, app: app, for: caller)
        }
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: .object(json)))
    }

    /// Saves in the preferences: each command the agent changed waits in
    /// ``ProjectPreferences/pendingCommands``, beside the user's own, which stay as they are; the copy
    /// list replaces the user's, presets it does not name aside.
    private func saveOnThisMac(_ arguments: WorkspaceSettingsArguments, app: AppStore, for caller: Caller) -> Saved {
        let before = app.preferences(for: caller.root)
        var after = before
        after.workspaceSetupAnswered = true
        for command in PendingWorkspaceCommands.Command.allCases {
            let own = WorkspaceConfig.normalizedCommand(
                command.pick(
                    setup: before.setupCommand,
                    teardown: before.teardownCommand,
                    fullSetup: before.fullSetupCommand
                )
            )
            // The command in use now, as `ProjectWorkspaceSettings.read` picks it: one left out keeps
            // waiting or stays the user's.
            var current = own
            if let pending = before.pendingCommands {
                current = WorkspaceConfig.normalizedCommand(pending.command(command, else: own))
            }
            let change = command.pick(
                setup: arguments.setup,
                teardown: arguments.teardown,
                fullSetup: arguments.fullSetup
            )
            let text = Self.applied(change, to: current)
            guard text != current else { continue }
            // Back to the user's own text the command no longer waits; any other text is the agent's.
            after.pendingCommands =
                text == own
                ? after.pendingCommands?.without([command])
                : .waiting(command, as: text, by: .agent(caller.agent), besides: after.pendingCommands)
        }
        if case .set(let copied) = arguments.copy {
            let list = WorkspaceCopyList(
                stored: before.copyPaths ?? WorkspaceConfig.defaultCopy,
                sync: before.syncPaths,
                removedPresets: before.removedPresets
            ).replacingLines(copied: copied, synced: arguments.synced)
            after.copyPaths = list.copied == WorkspaceConfig.defaultCopy ? nil : list.copied
            after.syncPaths = list.synced
            after.removedPresets = list.removedPresets
        }
        caller.project.updatePreferences { $0 = after }
        let previous = WorkspaceSettingsFields(before)
        let written = WorkspaceSettingsFields(after)
        guard previous != written else { return Saved(undo: nil, note: Self.unchanged) }
        // Without the project file a repository's copy list is `.worktreeinclude`'s: `copyPaths` waits behind it.
        let note =
            caller.project.workspaceSettings().copyFromRepository
            ? Self.savedBesideWorktreeInclude : Self.savedOnThisMac
        return Saved(undo: .preferences(previous: previous, written: written), note: note)
    }

    /// Changes `.drakkar/workspace.json`, only while it holds `bytes`; each changed command is named as
    /// the agent's in the preferences until the user allows them.
    private func saveToFile(
        _ arguments: WorkspaceSettingsArguments,
        config: WorkspaceConfig,
        bytes: Data,
        app: AppStore,
        for caller: Caller
    ) async throws -> Saved {
        // A command the file already has, newline aside, stays as written: its approval still holds.
        let setup = Self.change(arguments.setup, of: config.setup)
        let teardown = Self.change(arguments.teardown, of: config.teardown)
        let fullSetup = Self.change(arguments.fullSetup, of: config.fullSetup)
        var copy = WorkspaceConfigChange<[String]>.unchanged
        var sync = WorkspaceConfigChange<[String]>.unchanged
        var removed = WorkspaceConfigChange<[String]>.unchanged
        if case .set(let copied) = arguments.copy {
            let list = WorkspaceCopyList(
                stored: config.copy ?? [],
                sync: config.sync,
                removedPresets: config.removedPresets
            ).replacingLines(copied: copied, synced: arguments.synced)
            if list.copied != config.copy { copy = .set(list.copied) }
            if list.synced != config.sync { sync = .set(list.synced) }
            if list.removedPresets != (config.removedPresets ?? []) {
                removed = list.removedPresets.isEmpty ? .clear : .set(list.removedPresets)
            }
        }
        if setup == .unchanged, teardown == .unchanged, fullSetup == .unchanged, copy == .unchanged,
            sync == .unchanged, removed == .unchanged
        {
            return Saved(undo: nil, note: Self.unchanged)
        }
        let written = try await WorkspaceFiles.replaceConfig(
            setup: setup,
            teardown: teardown,
            fullSetup: fullSetup,
            copy: copy,
            sync: sync,
            removedPresets: removed,
            in: caller.root,
            expecting: bytes
        )
        // Read after the await: the preferences may have changed meanwhile.
        let pendingBefore = app.preferences(for: caller.root).pendingCommands
        var pendingWritten = pendingBefore
        for command in PendingWorkspaceCommands.Command.allCases {
            let change = command.pick(setup: setup, teardown: teardown, fullSetup: fullSetup)
            guard change != .unchanged else { continue }
            let current = WorkspaceConfig.normalizedCommand(
                command.pick(setup: config.setup, teardown: config.teardown, fullSetup: config.fullSetup)
            )
            pendingWritten = .waiting(
                command,
                as: Self.applied(change, to: current),
                by: .agent(caller.agent),
                besides: pendingWritten
            )
        }
        caller.project.updatePreferences { entry in
            entry.pendingCommands = pendingWritten
            entry.workspaceSetupAnswered = true
        }
        return Saved(
            undo: .file(
                previous: bytes,
                written: written,
                pendingBefore: pendingBefore,
                pendingWritten: pendingWritten
            ),
            note: Self.savedToFile
        )
    }

    /// Shows the save in the window of the caller's project, unless its Workspace settings are open.
    private func notify(_ change: UUID, app: AppStore, for caller: Caller) {
        guard caller.project.workspaceSettingsOpenCount == 0,
            let window = app.window(of: caller.project)
        else { return }
        // The workspace (its branch's name), not the tab: a tab may be titled "workspace setup".
        let workspace = caller.project.workspace(of: caller.tab)
        let name = workspace.isMain ? caller.project.mainName : workspace.name
        let project = caller.project.project.name
        app.showWorkspaceNotice(
            WorkspaceNotice(
                windowID: window.id,
                project: caller.root,
                agent: caller.agent,
                kind: .agentSaved(change: change),
                title: "Workspaces set up · \(project)",
                detail: "\(project) · \(name)"
            )
        )
    }

    /// Why the synced line `path` was not saved.
    private static func notSyncedReason(_ path: String) -> String {
        guard WorkspaceCopyList.namesOnePath(path) else {
            return "Only one path can be synced, not a pattern; send it as a string to copy it."
        }
        return "Add \(path) to .gitignore to sync it."
    }

    /// The command `change` leaves of `current`, both normalized.
    private static func applied(_ change: WorkspaceConfigChange<String>, to current: String?) -> String? {
        switch change {
        case .unchanged: current
        case .set(let command): command
        case .clear: nil
        }
    }

    /// `change` of a command the file holds as `current`; `.unchanged` when it would keep its text.
    private static func change(_ change: WorkspaceConfigChange<String>, of current: String?)
        -> WorkspaceConfigChange<String>
    {
        applied(change, to: WorkspaceConfig.normalizedCommand(current)) == WorkspaceConfig.normalizedCommand(current)
            ? .unchanged : change
    }

    private static let savedOnThisMac =
        "Saved on this Mac. The copy list applies now; the commands wait for the user's Allow."
    private static let savedBesideWorktreeInclude =
        "Saved on this Mac. The copy list is read from \(WorkspaceConfig.worktreeIncludePath); edit that file to "
        + "change it. The commands wait for the user's Allow."
    private static let savedToFile =
        "Saved to \(WorkspaceConfig.relativePath). The copy list applies now; the commands wait for the "
        + "user's Allow."
    private static let unchanged = "Nothing changed."
    private static let carriedOnThisMac =
        ".drakkar/ is kept out of git and copied into workspaces and agent copies by Drakkar."

    /// What Drakkar does with `.drakkar/` beside the project's file, for the agent; `nil` when there is
    /// nothing to say: no scripts going to git with the file, or git could not tell.
    private static func fileFolderNote(_ folder: DrakkarFolderFiles, sharing: WorkspaceFileSharing) -> String? {
        switch (folder.isTracked, sharing) {
        case (true, _):
            return ".drakkar/ is in git: new or changed scripts there are changes to commit with the code."
        case (false, .keptLocal):
            return ".drakkar/ is kept out of git (Kept local); Drakkar copies it into workspaces and agent copies."
        case (false, .committed) where !folder.scripts.isEmpty:
            return "The commands use the scripts in .drakkar/ (\(folder.scripts.joined(separator: ", "))); they go "
                + "to git with workspace.json (Committed). Do not commit them unless the user asks."
        default:
            return nil
        }
    }

    private static func text(of error: any Error) -> String {
        let file = WorkspaceConfig.relativePath
        switch error {
        case WorkspaceFilesError.changedMeanwhile:
            return "\(file) changed meanwhile, so nothing was saved; call save_workspace_settings again."
        case WorkspaceFilesError.readFailed(_, let reason):
            return "\(file) cannot be read, so nothing was saved: \(reason)"
        case WorkspaceFilesError.writeFailed(_, let reason):
            return "Could not write \(file): \(reason)"
        default:
            return "Could not save the workspace settings: \(error.localizedDescription)"
        }
    }
}
