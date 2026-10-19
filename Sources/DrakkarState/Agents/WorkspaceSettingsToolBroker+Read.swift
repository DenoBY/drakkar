import DrakkarCore
import DrakkarServices
import Foundation

extension WorkspaceSettingsToolBroker {
    /// `workspace_settings`: the project's settings as Drakkar applies them, the last setup and teardown
    /// run of each workspace and the guide of Ask claude to set up; nothing changes.
    func readSettings(app: AppStore, for caller: Caller) async -> MCPToolResult {
        let project = caller.project
        let folder = await project.drakkarFolder()
        let sharing = await project.workspaceFileSharing()
        let ignored = await app.services.workspaceFiles.ignoredAgentRoots(in: caller.root)
        // Read after the awaits: the settings may have changed meanwhile.
        let settings = project.workspaceSettings()
        let preferences = app.preferences(for: caller.root)
        var json: [String: LSPAny] = [
            "settings": .object(
                Self.facts(of: settings, preferences: preferences, folder: folder, sharing: sharing, ignored: ignored)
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

    /// What one workspace's last setup and teardown came to, as the log keeps them.
    private func lastRuns(of workspace: WorkspaceModel, in project: ProjectStore) -> [String: LSPAny] {
        let runs = project.services.workspaceRuns.lastRuns(in: PathKey.normalized(workspace.path))
        var object: [String: LSPAny] = [
            "workspace": .string(workspaces.id(of: workspace, in: project)),
            "setup": runs?.setup.map { .object(Self.facts(of: $0)) } ?? "no run recorded",
        ]
        if let teardown = runs?.teardown { object["teardown"] = .object(Self.facts(of: teardown)) }
        if project.runsCommand(at: workspace.path) { object["now"] = "a setup or teardown is running" }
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

    /// Where the settings are kept, the commands, the copy list as applied and what Drakkar brings itself.
    private static func facts(
        of settings: WorkspaceSettingsSnapshot,
        preferences: ProjectPreferences,
        folder: DrakkarFolderFiles,
        sharing: WorkspaceFileSharing,
        ignored: Set<String>
    ) -> [String: LSPAny] {
        let inFile = settings.source == .repoFile
        let applied = settings.copy.filter {
            !isAgentFile($0, ignored: ignored) && !WorkspaceConfig.namesDrakkarFolder($0)
        }
        var object: [String: LSPAny] = [
            "stored_in": .string(storedIn(inFile: inFile, sharing: sharing)),
            "setup": settings.setup.map(LSPAny.string) ?? .null,
            "teardown": settings.teardown.map(LSPAny.string) ?? .null,
            "copy": .array(applied.map(LSPAny.string)),
            "copy_read_from": .string(
                inFile
                    ? WorkspaceConfig.relativePath
                    : settings.copyFromRepository ? WorkspaceConfig.worktreeIncludePath : "this Mac"
            ),
            "brought_by_drakkar": .array(brought(folder: folder, inFile: inFile, sharing: sharing, ignored: ignored)),
        ]
        let leftOut = settings.copy.filter { !applied.contains($0) }
        if !leftOut.isEmpty {
            object["copy_left_out"] = .string(
                leftOut.joined(separator: ", ") + ": Drakkar brings these itself, so the copy list does not copy them"
            )
        }
        if let pending = settings.pending {
            let waiting = preferences.pendingCommands?.waiting ?? []
            let names = PendingWorkspaceCommands.Command.allCases.filter {
                inFile
                    ? $0.pick(setup: pending.commands.setup, teardown: pending.commands.teardown) != nil
                    : waiting.contains($0)
            }
            object["waiting_for_allow"] = .object([
                "commands": .array(names.map { .string($0.rawValue) }),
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

    /// What reaches every workspace without the copy list: the agent files git ignores and `.drakkar/`.
    private static func brought(
        folder: DrakkarFolderFiles,
        inFile: Bool,
        sharing: WorkspaceFileSharing,
        ignored: Set<String>
    ) -> [LSPAny] {
        var lines = AgentFileSet.all.flatMap(\.roots).filter(ignored.contains).map { root in
            LSPAny.string("\(root): an agent file git ignores, copied into every workspace and agent copy")
        }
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
        guard settings.setup != nil || settings.teardown != nil else { return "none: no setup and no teardown" }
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

    private static func author(_ author: PendingWorkspaceCommands.Author) -> String {
        switch author {
        case .agent(let agent): "\(agent.name), with save_workspace_settings"
        case .projectFile: "moved from \(WorkspaceConfig.relativePath) before the user allowed them"
        }
    }
}
