import DrakkarCore
import DrakkarServices
import Foundation

extension WorkspaceSettingsToolBroker {
    /// `workspace_settings`: the project's settings as Drakkar applies them, the last setup, full setup
    /// and teardown run of each workspace and the guide of Ask claude to set up; nothing changes.
    func readSettings(app: AppStore, for caller: Caller) async -> MCPToolResult {
        let project = caller.project
        let folder = await project.drakkarFolder()
        let sharing = await project.workspaceFileSharing()
        var synced = project.workspaceSettings().sync
        var lines = await project.copyListFacts(for: synced)
        // Re-read after the await: the settings may have changed meanwhile, and the facts must be of their
        // synced lines.
        var settings = project.workspaceSettings()
        while settings.sync != synced {
            synced = settings.sync
            lines = await project.copyListFacts(for: synced)
            settings = project.workspaceSettings()
        }
        let preferences = app.preferences(for: caller.root)
        var json: [String: LSPAny] = [
            "settings": .object(
                Self.facts(of: settings, preferences: preferences, folder: folder, sharing: sharing, lines: lines)
                    .merging(["commands": .string(Self.commandsState(of: settings, in: project))]) { $1 }
            ),
            "workspaces": .array(
                project.workspaces.map { workspace in .object(lastRuns(of: workspace, in: project)) }
            ),
            "guide": .string(WorkspaceSetupGuide.rules),
        ]
        if let removed = project.services.workspaceRuns.lastRemoved(in: PathKey.normalized(caller.root)) {
            var object = Self.facts(of: removed.run)
            object["workspace"] = .string(removed.workspace)
            json["last_teardown_of_a_deleted_workspace"] = .object(object)
        }
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: .object(json)))
    }

    /// What one workspace's last setup, full setup and teardown came to, as the log keeps them.
    private func lastRuns(of workspace: WorkspaceModel, in project: ProjectStore) -> [String: LSPAny] {
        let runs = project.services.workspaceRuns.lastRuns(in: PathKey.normalized(workspace.path))
        var object: [String: LSPAny] = [
            "workspace": .string(project.toolName(of: workspace)),
            "setup": runs?.setup.map { .object(Self.facts(ofSetup: $0)) } ?? "no run recorded",
        ]
        if let full = runs?.fullSetup { object["full_setup"] = .object(Self.facts(ofSetup: full)) }
        if let teardown = runs?.teardown { object["teardown"] = .object(Self.facts(of: teardown)) }
        if project.runsFullSetup(at: workspace.path) {
            object["now"] = "the full setup is running"
        } else if project.runsCommand(at: workspace.path) {
            object["now"] = "a setup or teardown is running"
        }
        return object
    }

    /// One setup run for the agent, as ``facts(of:)`` gives it; a stopped setup says who stopped it.
    static func facts(ofSetup run: WorkspaceCommandRun) -> [String: LSPAny] {
        var object = facts(of: run)
        // Nothing but the user stops a setup: Stop setup on its row, or Delete.
        if run.result == .cancelled { object["result"] = "stopped by the user in Drakkar before it ended" }
        return object
    }

    /// One run for the agent: command, outcome, exit status, start, duration and the end of the output.
    static func facts(of run: WorkspaceCommandRun) -> [String: LSPAny] {
        var object: [String: LSPAny] = [
            "command": .string(run.command),
            "result": .string(run.summary),
            "started": .string(run.started.formatted(Date.ISO8601FormatStyle(timeZone: .current))),
        ]
        if case .failed(let status) = run.result { object["exit_status"] = .number(Double(status)) }
        if run.succeeded { object["exit_status"] = 0 }
        if let duration = run.duration { object["duration_seconds"] = .number((duration * 10).rounded() / 10) }
        if !run.output.isEmpty { object["output"] = .string(run.output) }
        if run.isOutputCut {
            object["output_cut"] = .string(
                "only the last \(WorkspaceCommandRun.outputLines) lines (at most "
                    + "\(WorkspaceCommandRun.outputBytes / 1024) KB) are kept"
            )
        }
        return object
    }

    /// Where the settings are kept, the commands, the copy list with its modes and what Drakkar brings itself.
    private static func facts(
        of settings: WorkspaceSettingsSnapshot,
        preferences: ProjectPreferences,
        folder: DrakkarFolderFiles,
        sharing: WorkspaceFileSharing,
        lines: CopyListFacts
    ) -> [String: LSPAny] {
        let inFile = settings.source == .repoFile
        let list = settings.copyList
        var object: [String: LSPAny] = [
            "stored_in": .string(storedIn(inFile: inFile, sharing: sharing)),
            "setup": settings.setup.map(LSPAny.string) ?? .null,
            "full_setup": settings.fullSetup.map(LSPAny.string) ?? .null,
            "teardown": settings.teardown.map(LSPAny.string) ?? .null,
            "copy": .array(list.rows.map { entry(of: $0, lines: lines) }),
            "copy_read_from": .string(
                inFile
                    ? WorkspaceConfig.relativePath
                    : settings.copyFromRepository ? WorkspaceConfig.worktreeIncludePath : "this Mac"
            ),
            "presets": .array(presets(of: list)),
            "brought_by_drakkar": .array(brought(folder: folder, inFile: inFile, sharing: sharing)),
        ]
        if let pending = settings.pending {
            let waiting = preferences.pendingCommands?.waiting ?? []
            let names = PendingWorkspaceCommands.Command.allCases.filter {
                inFile
                    ? $0.pick(
                        setup: pending.commands.setup,
                        teardown: pending.commands.teardown,
                        fullSetup: pending.commands.fullSetup
                    ) != nil
                    : waiting.contains($0)
            }
            object["waiting_for_allow"] = .object([
                "commands": .array(names.map { .string(toolName(of: $0)) }),
                "by": .string(author(pending.by)),
            ])
        }
        return object
    }

    private static func storedIn(inFile: Bool, sharing: WorkspaceFileSharing) -> String {
        guard inFile else { return "This Mac: in Drakkar's own settings, not in the repository" }
        switch sharing {
        case .committed: return "Project: \(WorkspaceConfig.relativePath), Committed (goes to git with the code)"
        case .keptLocal: return "Project: \(WorkspaceConfig.relativePath), Kept local (.drakkar/ is kept out of git)"
        }
    }

    /// One line of the copy list: its path and mode, and why a synced one is not synced.
    private static func entry(of row: CopyRow, lines: CopyListFacts) -> LSPAny {
        var object: [String: LSPAny] = ["path": .string(row.path), "mode": .string(row.mode.rawValue)]
        if row.mode == .sync, !lines.canSync(row.path) {
            object["note"] = "git does not ignore it here, so new workspaces do not sync it"
        }
        return .object(object)
    }

    /// The presets synced without an entry, and those the user removed; a listed one is in "copy".
    private static func presets(of list: WorkspaceCopyList) -> [LSPAny] {
        let implicit = Set(list.implicitPresets.map(\.path))
        return SyncPreset.all.compactMap { preset in
            let state: String
            if implicit.contains(preset.path) {
                state = "synced without an entry, when the project has it and git ignores it"
            } else if list.removedPresets.contains(preset.path) {
                state = "removed by the user: neither synced nor copied"
            } else {
                return nil
            }
            return .object([
                "path": .string(preset.path),
                "agent": .string(preset.agent),
                "state": .string(state),
            ])
        }
    }

    /// What reaches every workspace without the copy list: `.drakkar/`.
    private static func brought(folder: DrakkarFolderFiles, inFile: Bool, sharing: WorkspaceFileSharing) -> [LSPAny] {
        var lines: [LSPAny] = []
        let scripts = folder.scripts.joined(separator: ", ")
        if folder.isCarried(inProjectFile: inFile, keptLocal: sharing == .keptLocal) {
            lines.append(.string(".drakkar/ (\(scripts)): kept out of git, copied into every workspace and agent copy"))
        } else if !folder.scripts.isEmpty {
            lines.append(
                .string(".drakkar/ (\(scripts)): each setup and teardown runs with the main checkout's copy of it")
            )
        }
        return lines
    }

    /// Whether the commands run, for the agent.
    private static func commandsState(of settings: WorkspaceSettingsSnapshot, in project: ProjectStore) -> String {
        guard settings.setup != nil || settings.fullSetup != nil || settings.teardown != nil else {
            return "none: no setup, no full setup and no teardown"
        }
        guard let approvable = settings.approvable else { return "the user's own: they run without asking" }
        if settings.pending != nil {
            return "waiting for the user's Allow in Workspace settings: they do not run until then"
        }
        if settings.isSkipped {
            return "skipped: the user answered Run this setup? with Skip, so they do not run"
        }
        if settings.isApproved { return "allowed by the user: they run while .drakkar/ stays as it was allowed" }
        let changed = project.changedFiles(of: approvable)
        guard changed.isEmpty else {
            return "not allowed as they are: \(changed.joined(separator: ", ")) changed since the user allowed them; "
                + "Drakkar asks the user (Run this setup?) before the next run"
        }
        return "not allowed yet: Drakkar asks the user (Run this setup?) before they first run"
    }

    /// The command as the tools name it: `setup`, `full_setup`, `teardown`.
    private static func toolName(of command: PendingWorkspaceCommands.Command) -> String {
        command.pick(setup: "setup", teardown: "teardown", fullSetup: "full_setup")
    }

    private static func author(_ author: PendingWorkspaceCommands.Author) -> String {
        switch author {
        case .agent(let agent): "\(agent.name), with save_workspace_settings"
        case .projectFile: "moved from \(WorkspaceConfig.relativePath) before the user allowed them"
        }
    }
}
